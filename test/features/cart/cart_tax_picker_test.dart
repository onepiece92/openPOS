// The cart's tax picker: a toggle per rate, for this sale only.
import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'package:pos_app/core/database/app_database.dart';
import 'package:pos_app/core/providers/database_provider.dart';
import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/core/utils/currency_formatter.dart';
import 'package:pos_app/features/cart/domain/cart_item.dart';
import 'package:pos_app/features/cart/presentation/providers/cart_notifier.dart';
import 'package:pos_app/features/cart/presentation/providers/held_orders_notifier.dart';
import 'package:pos_app/features/cart/presentation/widgets/order_summary.dart';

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

  Future<int> rate(String name, double r,
          {bool inclusive = false, bool compound = false}) =>
      db.taxDao.upsertRate(TaxRatesCompanion.insert(
          name: name,
          rate: r,
          inclusionType: Value(inclusive ? 'inclusive' : 'exclusive'),
          isCompound: Value(compound)));

  Future<ProviderContainer> pump(WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 1600);
    addTearDown(tester.view.reset);
    final c = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(db),
      settingsBoxProvider.overrideWithValue(settings),
      heldOrdersBoxProvider.overrideWithValue(Hive.box('held_orders')),
    ]);
    addTearDown(c.dispose);
    c.read(cartProvider.notifier).addItem(CartItem(
        productId: 1, name: 'Tea', unitPrice: 100, quantity: 1, isTaxable: true));
    final router = GoRouter(routes: [
      GoRoute(
          path: '/',
          builder: (_, __) => Scaffold(
                body: Consumer(
                    builder: (_, ref, __) => OrderSummary(
                        summary: ref.watch(cartSummaryProvider),
                        fmt: CurrencyFormatter(symbol: r'$', locale: 'en_US'))),
              )),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
        container: c, child: MaterialApp.router(routerConfig: router)));
    await tester.pumpAndSettle();
    return c;
  }

  testWidgets('toggles add and remove rates for this sale; defaults stay',
      (tester) async {
    final cgst = await rate('CGST', 0.09);
    final sgst = await rate('SGST', 0.09);
    await settings.put('default_tax_ids', [cgst]);
    final c = await pump(tester);
    expect(find.text('CGST (9%)'), findsOneWidget);

    await tester.tap(find.text('Change Taxes'));
    await tester.pumpAndSettle();
    expect(find.text('Taxes for this sale'), findsOneWidget);
    await tester.tap(find.byKey(ValueKey('cart-tax-$sgst')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();

    expect(c.read(selectedTaxRatesProvider), [cgst, sgst]);
    expect(find.text('SGST (9%)'), findsOneWidget);
    expect(c.read(cartSummaryProvider).total, 118);
    expect(c.read(defaultTaxIdsProvider), [cgst]);

    // The × on a row takes just that rate off.
    await tester.tap(find.byKey(ValueKey('remove-tax-$cgst')));
    await tester.pumpAndSettle();
    expect(c.read(selectedTaxRatesProvider), [sgst]);
    expect(c.read(cartSummaryProvider).total, 109);
  });

  testWidgets('an inclusive on-top rate is refused next to an exclusive one',
      (tester) async {
    final sc = await rate('Service', 0.10);
    final vat = await rate('VAT', 0.13, inclusive: true, compound: true);
    await settings.put('default_tax_ids', [sc]);
    final c = await pump(tester);
    await tester.tap(find.text('Change Taxes'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey('cart-tax-$vat')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('tax-mix-refusal')), findsOneWidget);
    expect(c.read(selectedTaxRatesProvider), [sc]);
  });

  testWidgets('a held or old invalid mix shows "Not charged" on the cart',
      (tester) async {
    final sc = await rate('Service', 0.10);
    final vat = await rate('VAT', 0.13, inclusive: true, compound: true);
    // As a held ticket or an old box could carry it, past the toggles.
    await settings.put('default_tax_ids', [sc, vat]);
    final c = await pump(tester);
    expect(find.text("Not charged: VAT can't go with Service"), findsOneWidget);
    expect(c.read(cartSummaryProvider).total, 110);
  });
}
