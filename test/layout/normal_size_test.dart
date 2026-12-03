import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'package:pos_app/core/database/app_database.dart';
import 'package:pos_app/core/providers/database_provider.dart';
import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/core/services/audit_service.dart';
import 'package:pos_app/core/theme/app_theme.dart';
import 'package:pos_app/features/cart/data/ticket_sequence.dart'
    show heldOrdersBoxProvider;
import 'package:pos_app/features/cart/domain/cart_item.dart';
import 'package:pos_app/features/cart/presentation/payment_screen.dart';
import 'package:pos_app/features/cart/presentation/providers/cart_notifier.dart';
import 'package:pos_app/features/cloud_backup/presentation/cloud_backup_section.dart';
import 'package:pos_app/features/orders/presentation/order_detail_screen.dart';
import 'package:pos_app/shared/widgets/app_dialog.dart';

import '../_support/sales.dart';
import '../_support/temp_hive.dart';
import '../_support/test_db.dart';
import 'layout_support.dart';

/// At a common phone size (390 x 844, text 1.0) the small-screen fixes
/// change nothing: dialogs and the payment button keep their size and
/// place. The rects below were measured on main before the fixes.
/// The dialog's card (not the full-screen [Dialog] around it).
Finder dialogSurface() => find
    .descendant(of: find.byType(Dialog), matching: find.byType(Material))
    .first;

void main() {
  String rect(WidgetTester tester, Finder f) {
    final r = tester.getRect(f);
    String n(double v) => v.toStringAsFixed(1);
    return '${n(r.left)},${n(r.top)} ${n(r.width)}x${n(r.height)}';
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  /// A raw [AlertDialog] and an [AppDialog] with the same parts are laid
  /// out the same: dialog, title, content and every action.
  Future<void> sameAsAlertDialog(WidgetTester tester,
      {required String title,
      required String content,
      required List<String> actions}) async {
    useScreen(tester, size: kNormalScreen, textScale: 1.0);
    List<Widget> buttons() => [
          for (final (i, a) in actions.indexed)
            i == actions.length - 1
                ? FilledButton(onPressed: () {}, child: Text(a))
                : TextButton(onPressed: () {}, child: Text(a)),
        ];
    Future<Map<String, String>> measure(Widget dialog) async {
      await tester.pumpWidget(MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(body: Center(child: dialog))));
      return {
        'dialog': rect(tester, dialogSurface()),
        'title': rect(tester, find.text(title)),
        'content': rect(tester, find.text(content)),
        for (final a in actions) a: rect(tester, find.text(a)),
      };
    }

    final raw = await measure(AlertDialog(
        title: Text(title), content: Text(content), actions: buttons()));
    final app = await measure(AppDialog(
        title: Text(title), content: Text(content), actions: buttons()));
    expect(app, raw);
  }

  testWidgets('clear cart dialog: same as before', (tester) async {
    await sameAsAlertDialog(tester,
        title: 'Clear cart?',
        content: 'This cart is open from "Table 4".',
        actions: ['Delete Table 4', 'Close, keep ticket']);
  });

  testWidgets('Cloud backup delete-account confirm: same as before',
      (tester) async {
    await sameAsAlertDialog(tester,
        title: kCloudDeleteTitle,
        content: kCloudDeleteBody,
        actions: ['Cancel', kCloudDeleteAccount]);
  });

  testWidgets('refund dialog: same size and place as before', (tester) async {
    final db = openInMemoryDatabase();
    addTearDown(db.close);
    final settings = await tester.runAsync(openTempSettingsBox);
    await tester.runAsync(() => settings!
        .put(kFeaturesKey, {for (final f in Feature.values) f.name: true}));
    final id = await tester.runAsync(() async {
      final p = await seedProduct(db, sku: 'P', stock: 10);
      final id = await sell(db, AuditService(db), [line(p, qty: 3)]);
      await (db.update(db.orders)..where((o) => o.id.equals(id)))
          .write(const OrdersCompanion(tipAmount: Value(2)));
      return id;
    });
    useScreen(tester, size: kNormalScreen, textScale: 1.0);
    await withLayoutErrors((errors) async {
      await tester.pumpWidget(ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          settingsBoxProvider.overrideWithValue(settings!),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: OrderDetailScreen(orderId: id!),
        ),
      ));
      await settle(tester);
      await tester.tap(find.text('Refund'));
      await tester.pumpAndSettle();
      Finder inDialog(Finder f) =>
          find.descendant(of: find.byType(Dialog), matching: f);
      final got = {
        'dialog': rect(tester, dialogSurface()),
        'title': rect(tester, find.text('Refund order?')),
        'amount': rect(tester, find.widgetWithText(TextField, 'Refund amount')),
        'reason':
            rect(tester, find.widgetWithText(TextField, 'Reason (optional)')),
        'restock': rect(tester, find.byKey(const ValueKey('refund-restock'))),
        'cancel': rect(tester, inDialog(find.text('Cancel'))),
        'refund': rect(tester, inDialog(find.text('Refund'))),
      };
      expect(got, _refundBefore);
      expect(errors, isEmpty);
    });
  });

  testWidgets('payment: Confirm & Charge same size and place as before',
      (tester) async {
    final db = openInMemoryDatabase();
    addTearDown(db.close);
    final settings =
        await tester.runAsync(() => openTempSettingsBox(more: ['held_orders']));
    final p = await tester
        .runAsync(() => seedProduct(db, sku: 'TEA', stock: 0, price: 10));
    final c = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(db),
      settingsBoxProvider.overrideWithValue(settings!),
      heldOrdersBoxProvider.overrideWithValue(Hive.box<dynamic>('held_orders')),
    ]);
    addTearDown(c.dispose);
    c.read(cartProvider.notifier).restoreItem(CartItem(
        productId: p!,
        name: 'Tea',
        unitPrice: 10,
        quantity: 2,
        isTaxable: false));
    useScreen(tester, size: kNormalScreen, textScale: 1.0);
    final router = GoRouter(routes: [
      GoRoute(path: '/', builder: (_, __) => const PaymentScreen()),
    ]);
    await withLayoutErrors((errors) async {
      await tester.pumpWidget(UncontrolledProviderScope(
        container: c,
        child:
            MaterialApp.router(theme: AppTheme.light(), routerConfig: router),
      ));
      await settle(tester);
      final label = find.textContaining('Confirm & Charge');
      final got = {
        'button': rect(tester,
            find.ancestor(of: label, matching: find.byType(FilledButton))),
        'label': rect(tester, label),
        'cash': rect(tester, find.text('Cash')),
        'card': rect(tester, find.text('Card')),
      };
      expect(got, _paymentBefore);
      expect(errors, isEmpty);
    });
  });
}

// Measured on main (cee6565) before the fixes.
const _refundBefore = {
  'dialog': '40.0,172.0 310.0x500.0',
  'title': '64.0,196.0 262.0x44.0',
  'amount': '64.0,256.0 262.0x72.0',
  'reason': '64.0,340.0 262.0x52.0',
  'restock': '64.0,432.0 262.0x144.0',
  'cancel': '82.8,614.0 84.6x20.0',
  'refund': '211.4,616.5 90.6x15.0',
};
const _paymentBefore = {
  'button': '16.0,772.0 358.0x56.0',
  'label': '40.0,785.0 310.0x30.0',
  'cash': '61.0,125.5 52.0x13.0',
  'card': '181.0,125.5 52.0x13.0',
};
