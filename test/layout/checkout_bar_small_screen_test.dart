import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/features/guides/guides_catalog.dart';
import 'package:pos_app/features/sample_shop/presentation/sample_shop_banner.dart'
    show kSampleBannerButton;

import '../features/guides/guide_app.dart';
import 'layout_support.dart';

/// The sales screen's bottom bar at 320 px with text at 2x, every button
/// on (Save, Customer, Table): the cart button keeps a usable width and
/// the bar lays out without an error.
void main() {
  final app = GuideApp();
  setUp(app.setUp);

  testWidgets(
      'Save, Customer and Table on at 320 px, text 2x: the cart button is '
      'still wide enough to tap, no overflow', (tester) async {
    await app.loadSample(tester);
    await app.settings.put(kFeaturesKey, {
      ...(app.settings.get(kFeaturesKey) as Map),
      Feature.customers.name: true,
      Feature.tables.name: true,
      Feature.heldTickets.name: true,
    });
    await withLayoutErrors((errors) async {
      await app.pump(tester, size: kSmallScreen, textScale: 2.0);
      await tester.tap(guideTarget(kTargetFirstProduct).last);
      await app.settle(tester);
      expect(find.byKey(const ValueKey('checkout-customer')), findsOneWidget);
      expect(find.byKey(const ValueKey('checkout-table')), findsOneWidget);
      expect(find.byKey(const ValueKey('checkout-save')), findsOneWidget);
      final cart = tester.getRect(guideTarget(kTargetOpenCart));
      expect(cart.width, greaterThanOrEqualTo(96));
      expect(onScreen(tester, guideTarget(kTargetOpenCart)), isTrue);
      expect(errors.where((e) => e.contains('checkout_bar.dart')), isEmpty);
    });
  });

  testWidgets('room to spare: Save keeps its label', (tester) async {
    await app.loadSample(tester);
    // The test font draws every glyph a full em wide; without the two
    // square buttons there is room for the label at 390 px.
    await app.settings.put(kFeaturesKey, {
      ...(app.settings.get(kFeaturesKey) as Map),
      Feature.customers.name: false,
      Feature.tables.name: false,
      Feature.heldTickets.name: true,
    });
    await app.pump(tester, size: kNormalScreen, textScale: 1.0);
    await tester.tap(guideTarget(kTargetFirstProduct).last);
    await app.settle(tester);
    expect(
        find.descendant(
            of: find.byKey(const ValueKey('checkout-save')),
            matching: find.text('Save')),
        findsOneWidget);
  });

  for (final customers in [false, true]) {
    for (final tables in [false, true]) {
      testWidgets(
          'the sample-shop banner and the bottom bar at 320 px, text 2x '
          '(Customers ${customers ? 'on' : 'off'}, Tables '
          '${tables ? 'on' : 'off'}): no overflow', (tester) async {
        await app.loadSample(tester);
        await app.settings.put(kFeaturesKey, {
          ...(app.settings.get(kFeaturesKey) as Map),
          Feature.customers.name: customers,
          Feature.tables.name: tables,
          Feature.heldTickets.name: true,
        });
        await withLayoutErrors((errors) async {
          await app.pump(tester, size: kSmallScreen, textScale: 2.0);
          expect(
              find.byKey(const ValueKey('sample-shop-banner')), findsOneWidget);
          await tester.tap(guideTarget(kTargetFirstProduct).last);
          await app.settle(tester);
          expect(errors, isEmpty);
          expect(onScreen(tester, find.text(kSampleBannerButton)), isTrue);
          expect(
              clippedText(tester,
                  within: find.byKey(const ValueKey('sample-shop-banner'))),
              isEmpty);
        });
      });
    }
  }
}
