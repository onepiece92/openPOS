import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'package:pos_app/core/database/app_database.dart';
import 'package:pos_app/core/providers/database_provider.dart';
import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/core/theme/app_theme.dart';
import 'package:pos_app/features/cart/data/ticket_sequence.dart'
    show heldOrdersBoxProvider;
import 'package:pos_app/features/cart/domain/cart_item.dart';
import 'package:pos_app/features/cart/presentation/payment_screen.dart';
import 'package:pos_app/features/cart/presentation/providers/cart_notifier.dart';
import 'package:pos_app/features/guides/guides_catalog.dart'
    show kFirstSaleTitle;
import 'package:pos_app/features/help/presentation/learn_screen.dart';
import 'package:pos_app/features/products/presentation/product_form_screen.dart';
import 'package:pos_app/features/settings/presentation/store_profile_edit_screen.dart';

import '../_support/sales.dart';
import '../_support/temp_hive.dart';
import '../_support/test_db.dart';
import 'layout_support.dart';

/// Screens on a 320 px phone with 2x text: nothing overflows and no label
/// is cut off.
void main() {
  late AppDatabase db;

  setUp(() {
    db = openInMemoryDatabase();
    addTearDown(db.close);
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  /// [screen] under a router, with every feature on.
  Future<ProviderContainer> pump(WidgetTester tester, Widget screen,
      {Size size = kSmallScreen, double textScale = 2.0}) async {
    final settings =
        await tester.runAsync(() => openTempSettingsBox(more: ['held_orders']));
    await tester.runAsync(() => settings!
        .put(kFeaturesKey, {for (final f in Feature.values) f.name: true}));
    final c = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(db),
      settingsBoxProvider.overrideWithValue(settings!),
      // Opened by openTempSettingsBox.
      heldOrdersBoxProvider.overrideWithValue(Hive.box<dynamic>('held_orders')),
    ]);
    addTearDown(c.dispose);
    useScreen(tester, size: size, textScale: textScale);
    final router = GoRouter(routes: [
      GoRoute(path: '/', builder: (_, __) => screen),
    ]);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: c,
      child: MaterialApp.router(theme: AppTheme.light(), routerConfig: router),
    ));
    await settle(tester);
    return c;
  }

  Future<ProviderContainer> pumpPayment(WidgetTester tester,
      {Size size = kSmallScreen, double textScale = 2.0}) async {
    final p = await tester
        .runAsync(() => seedProduct(db, sku: 'TEA', stock: 0, price: 1234.5));
    final c = await pump(tester, const PaymentScreen(),
        size: size, textScale: textScale);
    c.read(cartProvider.notifier).restoreItem(CartItem(
        productId: p!,
        name: 'Tea',
        unitPrice: 1234.5,
        quantity: 3,
        isTaxable: false));
    await settle(tester);
    return c;
  }

  testWidgets('payment: method chips and Confirm & Charge fit', (tester) async {
    await withLayoutErrors((errors) async {
      await pumpPayment(tester);
      expect(find.text('Card'), findsOneWidget);
      expect(errors, isEmpty);
      final confirm = find.textContaining('Confirm & Charge');
      expect(confirm, findsOneWidget);
      expect(clippedText(tester), isEmpty);
      // The whole label is inside its button.
      final button =
          find.ancestor(of: confirm, matching: find.byType(FilledButton));
      final b = tester.getRect(button);
      final t = tester.getRect(confirm);
      expect(t.top >= b.top && t.bottom <= b.bottom, isTrue,
          reason: 'label $t, button $b');
      expect(b.height, greaterThanOrEqualTo(56));
    });
  });

  testWidgets('product form: Category and Add Product fit', (tester) async {
    await tester.runAsync(() => db.into(db.categories).insert(
        CategoriesCompanion.insert(
            name: 'Seasonal specials and limited time offers')));
    await withLayoutErrors((errors) async {
      await pump(tester, const ProductFormScreen());
      expect(find.text('Category'), findsWidgets);
      expect(errors, isEmpty);
      expect(clippedText(tester), isEmpty);
      expect(find.text('Add Product'), findsOneWidget);

      // The long category can be picked and shows (cut with an ellipsis).
      await tester.ensureVisible(find.byType(DropdownButtonFormField<int?>));
      await tester.tap(find.byType(DropdownButtonFormField<int?>));
      await tester.pumpAndSettle();
      await tester
          .tap(find.text('Seasonal specials and limited time offers').last);
      await tester.pumpAndSettle();
      expect(errors, isEmpty);
    });
  });

  testWidgets('store profile: Save Profile fits', (tester) async {
    await withLayoutErrors((errors) async {
      await pump(tester, const StoreProfileEditScreen());
      expect(find.text('Save Profile'), findsOneWidget);
      expect(errors, isEmpty);
      expect(clippedText(tester), isEmpty);
    });
  });

  testWidgets('learn: "N min read" fits', (tester) async {
    await withLayoutErrors((errors) async {
      await pump(tester, const LearnScreen());
      // The guides come first (every feature is on here) and fit too.
      expect(find.text(kFirstSaleTitle), findsOneWidget);
      expect(clippedText(tester), isEmpty);
      for (var i = 0;
          i < 10 && find.textContaining('min read').evaluate().isEmpty;
          i++) {
        await tester.drag(find.byType(Scrollable).first, const Offset(0, -300));
        await tester.pumpAndSettle();
      }
      expect(find.textContaining('min read'), findsWidgets);
      expect(errors, isEmpty);
      expect(clippedText(tester), isEmpty);
    });
  });
}
