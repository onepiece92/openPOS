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
import 'package:pos_app/features/audit/presentation/audit_log_screen.dart';
import 'package:pos_app/features/cart/domain/cart_item.dart';
import 'package:pos_app/features/cart/domain/pos_filter_provider.dart';
import 'package:pos_app/features/cart/presentation/cart_detail_screen.dart';
import 'package:pos_app/features/cart/presentation/home.dart';
import 'package:pos_app/features/cart/presentation/providers/cart_notifier.dart';
import 'package:pos_app/features/cart/presentation/providers/held_orders_notifier.dart';
import 'package:pos_app/features/cart/presentation/widgets/customer_picker_sheet.dart';
import 'package:pos_app/features/cart/presentation/widgets/held_tickets_bar.dart';
import 'package:pos_app/features/cart/presentation/widgets/order_summary.dart';
import 'package:pos_app/features/cart/presentation/widgets/table_selector.dart';
import 'package:pos_app/features/cart/presentation/widgets/ticket_header.dart';
import 'package:pos_app/features/customers/presentation/customers_screen.dart';
import 'package:pos_app/features/expenses/presentation/expenses_screen.dart';
import 'package:pos_app/features/inventory/presentation/inventory_screen.dart';
import 'package:pos_app/features/orders/presentation/orders_screen.dart';
import 'package:pos_app/features/products/domain/products_provider.dart';
import 'package:pos_app/features/products/presentation/categories_screen.dart';
import 'package:pos_app/features/products/presentation/product_form_screen.dart';
import 'package:pos_app/features/products/presentation/products_screen.dart';
import 'package:pos_app/features/reports/presentation/dashboard_screen.dart';
import 'package:pos_app/features/shifts/presentation/close_history_screen.dart';
import 'package:pos_app/features/shifts/shift_settings.dart';
import 'package:pos_app/features/tables/presentation/tables_screen.dart';
import 'package:pos_app/features/tax/presentation/tax_settings_screen.dart';
import 'package:pos_app/shared/empty_state_text.dart';
import 'package:pos_app/shared/widgets/app_empty_state.dart';
import 'package:pos_app/features/reports/presentation/widgets/dashboard_body.dart';
import 'package:pos_app/features/reports/domain/report_data.dart';

import '../_support/sales.dart';
import '../_support/test_db.dart';

/// Empty screens that teach: each says what it is for in one sentence and
/// has one button for the first action; dead ends open the right screen;
/// "no results" can be cleared; features that are off stay invisible.
void main() {
  late Directory tmp;
  late Box<dynamic> settingsBox;
  late Box<dynamic> heldBox;
  late AppDatabase db;
  late ProviderContainer c;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('pos_empty_');
    Hive.init(tmp.path);
    settingsBox = await Hive.openBox<dynamic>('settings', bytes: Uint8List(0));
    heldBox = await Hive.openBox<dynamic>('held_orders', bytes: Uint8List(0));
    db = openInMemoryDatabase();
    c = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(db),
      settingsBoxProvider.overrideWithValue(settingsBox),
      heldOrdersBoxProvider.overrideWithValue(heldBox),
    ]);
  });
  tearDown(() async {
    c.dispose();
    await db.close();
    await Hive.close();
    await tmp.delete(recursive: true);
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 4; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump(const Duration(milliseconds: 250));
    }
  }

  /// [screen] at '/', every other route a stub that shows its own path.
  Future<void> pumpScreen(
    WidgetTester tester,
    Widget screen, {
    Size size = const Size(900, 1600),
    double textScale = 1,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final router = GoRouter(routes: [
      GoRoute(path: '/', builder: (_, __) => screen),
      for (final p in [
        '/products/add',
        '/pos',
        '/tables',
        '/customers',
        '/tax',
        '/cart',
        kCloseDayRoute,
      ])
        GoRoute(path: p, builder: (_, __) => Scaffold(body: Text('route:$p'))),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: c,
      child: MaterialApp.router(
        routerConfig: router,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
      ),
    ));
    await settle(tester);
  }

  Finder key(String k) => find.byKey(ValueKey(k));

  void expectButton(WidgetTester tester, String k, String label) {
    final f = key(k);
    expect(f, findsOneWidget, reason: k);
    expect(find.descendant(of: f, matching: find.text(label)), findsOneWidget);
    final size = tester.getSize(f);
    expect(size.height, greaterThanOrEqualTo(44));
    expect(size.width, greaterThanOrEqualTo(44));
  }

  Future<void> tapKey(WidgetTester tester, String k) async {
    await tester.ensureVisible(key(k));
    await tester.tap(key(k));
    await settle(tester);
  }

  group('A: the screens', () {
    testWidgets('1 Sales', (tester) async {
      await pumpScreen(tester, const CartScreen());
      expect(find.text(kEmptySalesTitle), findsOneWidget);
      expect(find.text(kEmptySalesBody), findsOneWidget);
      expectButton(tester, 'empty-sales-action', kAddProduct);
      await tapKey(tester, 'empty-sales-action');
      expect(find.text('route:/products/add'), findsOneWidget);
    });

    testWidgets('2 Products', (tester) async {
      await pumpScreen(tester, const ProductsScreen());
      expect(find.text(kEmptyProductsTitle), findsOneWidget);
      expect(find.text(kEmptyProductsBody), findsOneWidget);
      expectButton(tester, 'empty-products-action', kAddProduct);
      await tapKey(tester, 'empty-products-action');
      expect(find.text('route:/products/add'), findsOneWidget);
    });

    testWidgets('3 Inventory: no products', (tester) async {
      await pumpScreen(tester, const InventoryScreen());
      expect(find.text(kEmptyInventoryTitle), findsOneWidget);
      expect(find.text(kEmptyInventoryBody), findsOneWidget);
      expectButton(tester, 'empty-inventory-action', kAddProduct);
      await tapKey(tester, 'empty-inventory-action');
      expect(find.text('route:/products/add'), findsOneWidget);
    });

    testWidgets('3 Inventory: products but none track stock', (tester) async {
      await tester.runAsync(() async {
        await seedProduct(db, sku: 'Tea', stock: 0);
        await seedProduct(db, sku: 'Cake', stock: 0);
      });
      await pumpScreen(tester, const InventoryScreen());
      expect(find.text(kEmptyInventoryNoneTrackedTitle), findsOneWidget);
      expect(find.text(kEmptyInventoryTitle), findsNothing);
      expect(find.text(kEmptyInventoryBody), findsOneWidget);
      // No single action turns tracking on (it is per product), so no
      // button; the products stay listed, each with its own switch.
      expect(find.byType(FilledButton), findsNothing);
      expect(find.text('Tea'), findsWidgets);
    });

    testWidgets('3 Inventory: one product tracks stock', (tester) async {
      await tester.runAsync(() async {
        await seedProduct(db, sku: 'Tea', stock: 5);
        await seedProduct(db, sku: 'Cake', stock: 0);
      });
      await pumpScreen(tester, const InventoryScreen());
      expect(find.text(kEmptyInventoryNoneTrackedTitle), findsNothing);
      expect(find.text(kEmptyInventoryTitle), findsNothing);
    });

    testWidgets('4 Categories', (tester) async {
      await pumpScreen(tester, const CategoriesScreen());
      expect(find.text(kEmptyCategoriesTitle), findsOneWidget);
      expect(find.text(kEmptyCategoriesBody), findsOneWidget);
      expectButton(tester, 'empty-categories-action', kAddCategory);
      await tapKey(tester, 'empty-categories-action');
      expect(find.byType(BottomSheet), findsOneWidget);
    });

    testWidgets('5 Customers', (tester) async {
      await pumpScreen(tester, const CustomersScreen());
      expect(find.text(kEmptyCustomersTitle), findsOneWidget);
      expect(find.text(kEmptyCustomersBody), findsOneWidget);
      expectButton(tester, 'empty-customers-action', kAddCustomer);
      await tapKey(tester, 'empty-customers-action');
      expect(find.byType(BottomSheet), findsOneWidget);
    });

    testWidgets('6 Orders', (tester) async {
      await pumpScreen(tester, const OrdersScreen());
      expect(find.text(kEmptyOrdersTitle), findsOneWidget);
      expect(find.text(kEmptyOrdersBody), findsOneWidget);
      expectButton(tester, 'empty-orders-action', kStartSale);
      await tapKey(tester, 'empty-orders-action');
      expect(find.text('route:/pos'), findsOneWidget);
    });

    testWidgets('7 Expenses', (tester) async {
      await pumpScreen(tester, const ExpensesScreen());
      expect(find.text(kEmptyExpensesTitle), findsOneWidget);
      expect(find.text(kEmptyExpensesBody), findsOneWidget);
      expectButton(tester, 'empty-expenses-action', kAddExpense);
      await tapKey(tester, 'empty-expenses-action');
      expect(find.byType(BottomSheet), findsOneWidget);
    });

    testWidgets('8 Tax', (tester) async {
      await pumpScreen(tester, const TaxSettingsScreen());
      expect(find.text(kEmptyTaxTitle), findsOneWidget);
      expect(find.text(kEmptyTaxBody), findsOneWidget);
      expectButton(tester, 'empty-tax-action', kAddTaxRate);
      await tapKey(tester, 'empty-tax-action');
      expect(find.byType(BottomSheet), findsOneWidget);
    });

    testWidgets('9 Tables', (tester) async {
      await pumpScreen(tester, const TablesScreen());
      expect(find.text(kEmptyTablesTitle), findsOneWidget);
      expect(find.text(kEmptyTablesBody), findsOneWidget);
      expectButton(tester, 'empty-tables-action', kAddTable);
      await tapKey(tester, 'empty-tables-action');
      expect(find.byType(BottomSheet), findsOneWidget);
    });

    testWidgets('10 Cart: products exist, Browse products', (tester) async {
      await tester.runAsync(() => seedProduct(db, sku: 'Tea'));
      // Opened over the sell screen, so Browse products has a way back.
      await pumpScreen(tester, const _OpensCart());
      await tester.tap(find.text('open cart'));
      await settle(tester);
      expect(find.text(kEmptyCartTitle), findsOneWidget);
      expect(find.text(kEmptyCartBody), findsOneWidget);
      expectButton(tester, 'empty-cart-browse', kBrowseProducts);
      expect(key('empty-cart-add-product'), findsNothing);
      await tapKey(tester, 'empty-cart-browse');
      expect(find.text('open cart'), findsOneWidget);
    });

    testWidgets('10 Cart: no products, Add product instead', (tester) async {
      await pumpScreen(tester, const CartDetailScreen());
      expect(find.text(kEmptyCartTitle), findsOneWidget);
      expectButton(tester, 'empty-cart-add-product', kAddProduct);
      expect(key('empty-cart-browse'), findsNothing);
      await tapKey(tester, 'empty-cart-add-product');
      expect(find.text('route:/products/add'), findsOneWidget);
    });

    group('11 Reports', () {
      testWidgets('never sold: sentence and Start a sale (period has today)',
          (tester) async {
        await pumpScreen(tester, const DashboardScreen());
        expect(find.text(emptyReportsTitle('today')), findsOneWidget);
        expect(find.text(kEmptyReportsNeverSoldBody), findsOneWidget);
        expectButton(tester, 'empty-reports-action', kStartSale);
        await tapKey(tester, 'empty-reports-action');
        expect(find.text('route:/pos'), findsOneWidget);
      });

      test('a period includes today only when it covers now', () {
        final now = DateTime(2026, 11, 30, 12);
        ReportQuery q(DateTime from, DateTime to) =>
            ReportQuery(from: from, to: to, label: 'x');
        expect(periodIncludesToday(
            q(DateTime(2026, 11, 30), DateTime(2026, 11, 30, 23, 59)), now),
            isTrue);
        expect(periodIncludesToday(
            q(DateTime(2020, 1, 1), DateTime(2020, 1, 31, 23, 59)), now),
            isFalse);
      });

      testWidgets('never sold, period without today: sentence, no button',
          (tester) async {
        await pumpScreen(
            tester,
            Scaffold(
                body: DashboardBody(
                    data: _emptyData(),
                    symbol: r'$',
                    cs: const ColorScheme.light(),
                    periodLabel: 'Custom Range',
                    isCustomRange: true,
                    neverSold: true)));
        expect(find.text(emptyReportsTitle('custom range')), findsOneWidget);
        expect(find.text(kEmptyReportsNeverSoldBody), findsOneWidget);
        expect(key('empty-reports-action'), findsNothing);
      });

      testWidgets('has sold before: only the title', (tester) async {
        await tester.runAsync(() => db.ordersDao.insertOrder(
            OrdersCompanion.insert(
                subtotal: 10,
                total: 10,
                paymentMethod: 'cash',
                invoiceNo: const Value(1),
                createdAt:
                    Value(DateTime.now().subtract(const Duration(days: 400))))));
        await pumpScreen(tester, const DashboardScreen());
        expect(find.text(emptyReportsTitle('today')), findsOneWidget);
        expect(find.text(kEmptyReportsNeverSoldBody), findsNothing);
        expect(key('empty-reports-action'), findsNothing);
      });
    });

    testWidgets('12 Past closes', (tester) async {
      await pumpScreen(tester, const CloseHistoryScreen());
      expect(find.text(kEmptyClosesTitle), findsOneWidget);
      expect(find.text(kEmptyClosesBody), findsOneWidget);
      expectButton(tester, 'empty-closes-action', kCloseDayButton);
      await tapKey(tester, 'empty-closes-action');
      expect(find.text('route:$kCloseDayRoute'), findsOneWidget);
    });

    group('13/14 Held tickets', () {
      CartItem item(int id) => CartItem(
          productId: id,
          name: 'P$id',
          unitPrice: 10,
          quantity: 1,
          isTaxable: false);

      testWidgets(
          'Active tab can be seen empty (archive the last ticket with the '
          'sheet open); Archived tab says what it keeps', (tester) async {
        c.read(heldOrdersProvider.notifier).hold([item(1)], ticketNumber: '#1');
        await pumpScreen(tester,
            const Scaffold(bottomNavigationBar: HeldTicketsBar()));
        await tester.tap(find.textContaining('held ticket'), warnIfMissed: false);
        await settle(tester);
        await tester.tap(find.byTooltip('Archive'));
        await settle(tester);
        expect(find.text(kEmptyHeldTitle), findsOneWidget);
        expect(find.text(kEmptyHeldBody), findsOneWidget);
        expect(find.byType(FilledButton), findsNothing);
      });

      testWidgets('Archived tab, nothing archived', (tester) async {
        c.read(heldOrdersProvider.notifier).hold([item(1)], ticketNumber: '#1');
        await pumpScreen(tester,
            const Scaffold(bottomNavigationBar: HeldTicketsBar()));
        await tester.tap(find.textContaining('held ticket'), warnIfMissed: false);
        await settle(tester);
        await tester.tap(find.textContaining('Archived'));
        await settle(tester);
        expect(find.text(kEmptyArchivedTitle), findsOneWidget);
        expect(find.text(kEmptyArchivedBody), findsOneWidget);
        expect(find.byType(FilledButton), findsNothing);
      });
    });

    testWidgets('15 Audit log', (tester) async {
      await pumpScreen(tester, const AuditLogScreen());
      expect(find.text(kEmptyAuditTitle), findsOneWidget);
      expect(find.text(kEmptyAuditBody), findsOneWidget);
      expect(find.byType(FilledButton), findsNothing);
    });

    testWidgets('18 Bundle components', (tester) async {
      await pumpScreen(tester, const ProductFormScreen());
      await tester.ensureVisible(find.text('Composite / Bundle'));
      await tester.tap(find.text('Composite / Bundle'));
      await settle(tester);
      expect(find.text(kEmptyComponentsTitle), findsOneWidget);
      expect(find.text(kEmptyComponentsBody), findsOneWidget);
      // The form's own control is the one action: no second button.
      expect(find.text('Add component'), findsOneWidget);
      expect(find.text(kAddProduct), findsNothing);
    });
  });

  group('B: dead ends', () {
    testWidgets('table row with no tables opens Tables, cart kept',
        (tester) async {
      c.read(cartProvider.notifier).restoreItem(CartItem(
          productId: 1,
          name: 'Tea',
          unitPrice: 10,
          quantity: 2,
          isTaxable: false));
      await pumpScreen(tester,
          Scaffold(body: TableSelectorRow(session: c.read(cartSessionProvider))));
      expect(find.text('No tables defined'), findsOneWidget);
      expect(tester.getSize(find.byType(InkWell).first).height,
          greaterThanOrEqualTo(44));
      await tester.tap(find.text('No tables defined'));
      await settle(tester);
      expect(find.text('route:/tables'), findsOneWidget);
      expect(c.read(cartProvider), hasLength(1));
      expect(c.read(cartProvider).single.quantity, 2);
    });

    testWidgets('customer row with no customers opens Customers',
        (tester) async {
      c.read(cartProvider.notifier).restoreItem(CartItem(
          productId: 1,
          name: 'Tea',
          unitPrice: 10,
          quantity: 1,
          isTaxable: false));
      await pumpScreen(tester,
          Scaffold(body: TicketHeader(session: c.read(cartSessionProvider))));
      await tester.tap(find.text('Select customer (optional)'));
      await settle(tester);
      expect(find.text('route:/customers'), findsOneWidget);
      expect(c.read(cartProvider), hasLength(1));
    });

    testWidgets('tax picker with no rates has Add tax rate, cart kept',
        (tester) async {
      c.read(cartProvider.notifier).restoreItem(CartItem(
          productId: 1,
          name: 'Tea',
          unitPrice: 10,
          quantity: 1,
          isTaxable: true));
      final fmtOverride = c.read(cartSummaryProvider);
      await pumpScreen(
          tester,
          Scaffold(
              body: OrderSummary(
                  summary: fmtOverride,
                  fmt: c.read(currencyFormatterProvider))));
      await tester.tap(key('summary-tax'));
      await settle(tester);
      expect(find.text('No tax rates configured'), findsOneWidget);
      expectButton(tester, 'cart-tax-add-rate', kAddTaxRate);
      await tapKey(tester, 'cart-tax-add-rate');
      expect(find.text('route:/tax'), findsOneWidget);
      expect(c.read(cartProvider), hasLength(1));
    });
  });

  group('C: no search or filter results', () {
    testWidgets('sales grid: Clear search empties the visible field',
        (tester) async {
      await tester.runAsync(() => seedProduct(db, sku: 'Tea'));
      await pumpScreen(tester, const CartScreen());
      await tester.enterText(find.byType(TextField).first, 'zzz');
      await settle(tester);
      expect(find.text('No results'), findsOneWidget);
      expect(find.text(kClearSearch), findsOneWidget);
      await tester.tap(key('pos-clear-filter'));
      await settle(tester);
      expect(find.text('No results'), findsNothing);
      expect(tester.widget<TextField>(find.byType(TextField).first)
          .controller!.text, isEmpty);
      expect(find.text('Tea'), findsWidgets);
    });

    testWidgets('sales grid: favourites hint stays and can be cleared',
        (tester) async {
      await tester.runAsync(() => seedProduct(db, sku: 'Tea'));
      await pumpScreen(tester, const CartScreen());
      c.read(posFilterProvider.notifier).toggleFavoritesOnly();
      await settle(tester);
      expect(find.text(kNoFavoritesHint), findsOneWidget);
      expect(find.text(kClearFilter), findsOneWidget);
      await tester.tap(key('pos-clear-filter'));
      await settle(tester);
      expect(find.text(kNoFavoritesHint), findsNothing);
      expect(c.read(posFilterProvider).favoritesOnly, isFalse);
    });

    testWidgets('products', (tester) async {
      await tester.runAsync(() => seedProduct(db, sku: 'Tea'));
      await pumpScreen(tester, const ProductsScreen());
      await tester.tap(find.byTooltip('Search'));
      await settle(tester);
      await tester.enterText(find.byType(TextField).first, 'zzz');
      await settle(tester);
      expect(find.text('No products match your search.'), findsOneWidget);
      await tester.tap(find.text(kClearSearch));
      await settle(tester);
      expect(find.text('No products match your search.'), findsNothing);
      expect(tester.widget<TextField>(find.byType(TextField).first)
          .controller!.text, isEmpty);
      expect(c.read(productsFilterProvider).search, isEmpty);
    });

    testWidgets('customers', (tester) async {
      await tester.runAsync(() => seedCustomer(db));
      await pumpScreen(tester, const CustomersScreen());
      await tester.tap(find.byTooltip('Search'));
      await settle(tester);
      await tester.enterText(find.byType(TextField).first, 'zzz');
      await settle(tester);
      expect(find.text('No customers match your search.'), findsOneWidget);
      await tester.tap(find.text(kClearSearch));
      await settle(tester);
      expect(find.text('Asha'), findsOneWidget);
      expect(tester.widget<TextField>(find.byType(TextField).first)
          .controller!.text, isEmpty);
    });

    testWidgets('expenses: Clear filter shows all', (tester) async {
      late String other;
      await tester.runAsync(() async {
        final cats = await db.expensesDao.watchCategories().first;
        other = cats.last.name;
        await db.into(db.expenses).insert(ExpensesCompanion.insert(
            amount: 5, date: DateTime.now(), categoryId: cats.first.id));
      });
      await pumpScreen(tester, const ExpensesScreen());
      await tester.tap(find.text(other));
      await settle(tester);
      expect(find.text('No expenses in this category.'), findsOneWidget);
      await tester.tap(find.text(kClearFilter));
      await settle(tester);
      expect(find.text('No expenses in this category.'), findsNothing);
    });

    testWidgets('inventory', (tester) async {
      await tester.runAsync(() => seedProduct(db, sku: 'Tea', stock: 5));
      await pumpScreen(tester, const InventoryScreen());
      await tester.tap(find.byIcon(Icons.search_rounded));
      await settle(tester);
      await tester.enterText(find.byType(TextField).first, 'zzz');
      await settle(tester);
      expect(find.text('No products match.'), findsOneWidget);
      await tester.tap(find.text(kClearSearch));
      await settle(tester);
      expect(find.text('No products match.'), findsNothing);
      expect(tester.widget<TextField>(find.byType(TextField).first)
          .controller!.text, isEmpty);
    });

    testWidgets('orders', (tester) async {
      await tester.runAsync(() => db.ordersDao.insertOrder(
          OrdersCompanion.insert(
              subtotal: 10,
              total: 10,
              paymentMethod: 'cash',
              invoiceNo: const Value(1))));
      await pumpScreen(tester, const OrdersScreen());
      await tester.tap(find.byIcon(Icons.search_rounded).first);
      await settle(tester);
      await tester.enterText(find.byType(TextField).first, 'zzz');
      await settle(tester);
      expect(find.textContaining('No orders match'), findsOneWidget);
      await tester.tap(find.text(kClearSearch));
      await settle(tester);
      expect(find.textContaining('No orders match'), findsNothing);
      expect(tester.widget<TextField>(find.byType(TextField).first)
          .controller!.text, isEmpty);
    });

    testWidgets('customer picker sheet: message and Clear search',
        (tester) async {
      final customer = (await tester.runAsync(() async {
        final id = await seedCustomer(db);
        return (await db.customersDao.watchAll().first)
            .firstWhere((x) => x.id == id);
      }))!;
      await pumpScreen(
          tester,
          Scaffold(
              body: CustomerPickerSheet(
                  customers: [customer],
                  selectedId: null,
                  onSelect: (_) {})));
      await tester.enterText(find.byType(TextField), 'zzz');
      await settle(tester);
      expect(find.text(kNoCustomersMatch), findsOneWidget);
      await tester.tap(find.text(kClearSearch));
      await settle(tester);
      expect(find.text(kNoCustomersMatch), findsNothing);
      expect(find.text('Asha'), findsOneWidget);
    });
  });

  group('off features show nothing', () {
    testWidgets('customers off: no customer row, so no dead end to tap',
        (tester) async {
      await c.read(settingsProvider.notifier).setFeature(Feature.customers, false);
      await pumpScreen(tester,
          Scaffold(body: TicketHeader(session: c.read(cartSessionProvider))));
      expect(find.text('Select customer (optional)'), findsNothing);
      expect(find.byType(FilledButton), findsNothing);
    });

    testWidgets('tables off: no table row', (tester) async {
      await c.read(settingsProvider.notifier).setFeature(Feature.tables, false);
      await pumpScreen(tester,
          Scaffold(body: TicketHeader(session: c.read(cartSessionProvider))));
      expect(find.text('No tables defined'), findsNothing);
    });
  });

  group('a small phone at twice the text size', () {
    const small = Size(320, 568);
    final screens = <String, Widget>{
      'sales': const CartScreen(),
      'products': const ProductsScreen(),
      'inventory': const InventoryScreen(),
      'categories': const CategoriesScreen(),
      'customers': const CustomersScreen(),
      'orders': const OrdersScreen(),
      'expenses': const ExpensesScreen(),
      'tax': const TaxSettingsScreen(),
      'tables': const TablesScreen(),
      'cart': const CartDetailScreen(),
      'reports': const DashboardScreen(),
      'closes': const CloseHistoryScreen(),
      'audit': const AuditLogScreen(),
    };
    for (final e in screens.entries) {
      testWidgets('${e.key}: no overflow, the button is reachable',
          (tester) async {
        await pumpScreen(tester, e.value, size: small, textScale: 2);
        expect(tester.takeException(), isNull);
        if (find.byType(AppEmptyState).evaluate().isEmpty) {
          // A long list builds lazily: scroll down to the empty state.
          await tester.dragUntilVisible(find.byType(AppEmptyState),
              find.byType(Scrollable).first, const Offset(0, -200));
        }
        expect(find.byType(AppEmptyState), findsOneWidget);
      });
    }
  });
}

/// A page that opens the cart detail screen on top of itself.
class _OpensCart extends StatelessWidget {
  const _OpensCart();
  @override
  Widget build(BuildContext context) => Scaffold(
        body: TextButton(
          onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const CartDetailScreen())),
          child: const Text('open cart'),
        ),
      );
}

ReportData _emptyData() => const ReportData(
    revenue: 0,
    vatCollected: 0,
    costOfGoods: 0,
    soldLines: 0,
    uncostedLines: 0,
    expenses: 0,
    orderCount: 0,
    topProducts: [],
    payBreakdown: [],
    chartTitle: '',
    chartDates: [],
    chartTotals: [],
    chartHighlightIndex: -1);
