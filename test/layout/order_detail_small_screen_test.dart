import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pos_app/core/database/app_database.dart';
import 'package:pos_app/core/providers/database_provider.dart';
import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/core/services/audit_service.dart';
import 'package:pos_app/core/theme/app_theme.dart';
import 'package:pos_app/features/cart/domain/cart_item.dart';
import 'package:pos_app/features/orders/presentation/order_detail_screen.dart';

import '../_support/sales.dart';
import '../_support/temp_hive.dart';
import '../_support/test_db.dart';
import 'layout_support.dart';

/// Order detail on a 320 px phone with 2x text: the header, the receipt
/// rows and the Void / Refund dialogs fit, and every field of the dialogs
/// can be scrolled to and used.
void main() {
  late AppDatabase db;

  setUp(() {
    db = openInMemoryDatabase();
    addTearDown(db.close);
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  /// A card sale of a long-named product to a long-named customer, with a
  /// tip, so every optional row and dialog control shows.
  Future<void> pump(WidgetTester tester,
      {Size size = kSmallScreen, double textScale = 2.0}) async {
    final settings = await tester.runAsync(openTempSettingsBox);
    await tester.runAsync(() => settings!
        .put(kFeaturesKey, {for (final f in Feature.values) f.name: true}));
    final id = await tester.runAsync(() async {
      final p = await seedProduct(db, sku: 'P', stock: 10);
      final c = await db.customersDao.upsert(CustomersCompanion.insert(
          name: 'Alexandra Montgomery-Fitzgerald the Third'));
      final id = await sell(
          db,
          AuditService(db),
          [
            CartItem(
                productId: p,
                name: 'Extra large oat milk caramel macchiato with cream',
                unitPrice: 5,
                quantity: 3,
                isTaxable: false)
          ],
          customerId: c,
          paymentMethod: 'card');
      await (db.update(db.orders)..where((o) => o.id.equals(id)))
          .write(const OrdersCompanion(tipAmount: Value(2)));
      return id;
    });
    useScreen(tester, size: size, textScale: textScale);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        databaseProvider.overrideWithValue(db),
        settingsBoxProvider.overrideWithValue(settings!),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        initialRoute: '/order',
        routes: {
          '/': (_) => const Scaffold(),
          '/order': (_) => OrderDetailScreen(orderId: id!),
        },
      ),
    ));
    await settle(tester);
  }

  testWidgets('screen: header and receipt rows fit', (tester) async {
    await withLayoutErrors((errors) async {
      await pump(tester);
      expect(find.text('Refund'), findsOneWidget);
      expect(errors, isEmpty);
      expect(clippedText(tester), isEmpty);
    });
  });

  testWidgets('Void dialog: the reason field can be reached and used',
      (tester) async {
    await withLayoutErrors((errors) async {
      await pump(tester);
      await tester.tap(find.text('Void'));
      await tester.pumpAndSettle();
      expect(errors, isEmpty);
      expect(clippedText(tester, within: find.byType(Dialog)), isEmpty);

      final reason = find.widgetWithText(TextField, 'Reason (optional)');
      await scrollDialogTo(tester, reason);
      expect(shownInDialog(tester, reason), isTrue);
      await tester.enterText(reason, 'Wrong order');
      expect(find.text('Wrong order'), findsOneWidget);
      final voidButton =
          find.descendant(of: find.byType(Dialog), matching: find.text('Void'));
      expect(onScreen(tester, voidButton), isTrue);
      expect(errors, isEmpty);
    });
  });

  testWidgets('Refund dialog: every field and switch can be reached',
      (tester) async {
    await withLayoutErrors((errors) async {
      await pump(tester);
      await tester.tap(find.text('Refund'));
      await tester.pumpAndSettle();
      expect(errors, isEmpty);
      expect(clippedText(tester, within: find.byType(Dialog)), isEmpty);

      // A partial amount brings up "Also refund tip".
      final amount = find.widgetWithText(TextField, 'Refund amount');
      await scrollDialogTo(tester, amount);
      await tester.enterText(amount, '5');
      await tester.pumpAndSettle();

      final reason = find.widgetWithText(TextField, 'Reason (optional)');
      await scrollDialogTo(tester, reason);
      expect(shownInDialog(tester, reason), isTrue);
      await tester.enterText(reason, 'Spilled');

      // The tiles can be taller than the dialog at 2x text; their controls
      // are what must come into view.
      final tip = find.widgetWithText(CheckboxListTile, 'Also refund tip');
      final tipBox = find.descendant(of: tip, matching: find.byType(Checkbox));
      await scrollDialogTo(tester, tipBox);
      expect(shownInDialog(tester, tipBox), isTrue);
      await tester.tap(tipBox);
      await tester.pump();
      expect(tester.widget<CheckboxListTile>(tip).value, isTrue);

      final restock = find.byKey(const ValueKey('refund-restock'));
      final restockSwitch =
          find.descendant(of: restock, matching: find.byType(Switch));
      await scrollDialogTo(tester, restockSwitch);
      expect(shownInDialog(tester, restockSwitch), isTrue);
      await tester.tap(restockSwitch);
      await tester.pump();
      expect(tester.widget<SwitchListTile>(restock).value, isTrue);

      final refundButton = find.descendant(
          of: find.byType(Dialog), matching: find.text('Refund'));
      expect(onScreen(tester, refundButton), isTrue);
      expect(errors, isEmpty);
    });
  });
}
