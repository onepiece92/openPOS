import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pos_app/app.dart' show routerProvider;
import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/features/guides/guide_controller.dart';
import 'package:pos_app/features/guides/guides_catalog.dart';
import 'package:pos_app/features/guides/presentation/guide_host.dart';
import 'package:pos_app/features/guides/presentation/guide_launcher.dart';
import 'package:pos_app/features/sample_shop/data/sample_shop_loader.dart'
    show kSampleOrderCount;
import 'package:pos_app/features/sample_shop/presentation/setup_choice.dart'
    show kOpenSampleShop;
import 'package:pos_app/features/sample_shop/presentation/try_sample_shop_tile.dart'
    show kTrySampleConfirmTitle;

import '../../_support/sales.dart';
import 'guide_app.dart';

/// "Make your first sale" through the whole app: the dot on each real
/// control in turn, a real order at the end, and only ever in the sample
/// shop.
void main() {
  final app = GuideApp();
  setUp(app.setUp);

  Future<void> settle(WidgetTester tester, [int rounds = 10]) =>
      app.settle(tester, rounds);
  Future<ProviderContainer> pumpApp(WidgetTester tester) => app.pump(tester);
  Future<void> loadSample(WidgetTester tester) => app.loadSample(tester);
  Future<int> orderCount(WidgetTester tester) => app.orderCount(tester);
  Finder target(String id) => guideTarget(id);

  /// The dot is on [id]'s top-right corner, and the dot (with its edge)
  /// covers none of the control's text. The ring around it is a faint
  /// halo, drawn under nothing.
  void expectDotOn(WidgetTester tester, String id) {
    final t = target(id);
    expect(t, findsWidgets, reason: id);
    final rect = tester.getRect(t.last);
    final dot = find.byType(GuideDot);
    expect(dot, findsOneWidget, reason: 'dot for $id');
    // On the corner (nudged in only to keep the ring on screen).
    expect((tester.getCenter(dot) - rect.topRight).distance,
        lessThanOrEqualTo(kGuideRingRadius),
        reason: id);
    final ring = Rect.fromCircle(
        center: tester.getCenter(dot), radius: kGuideDotRadius + 2);
    for (final text in find
        .descendant(of: t.last, matching: find.byType(Text))
        .evaluate()) {
      final r = tester.getRect(find.byWidget(text.widget));
      expect(r.overlaps(ring), isFalse,
          reason: '$id: the dot covers "${(text.widget as Text).data}"');
    }
  }

  testWidgets(
      'Make your first sale, end to end in the sample shop: the dot on each '
      'real control, a real sample order, ticked in Learn', (tester) async {
    await loadSample(tester);
    final before = await orderCount(tester);
    expect(before, kSampleOrderCount);
    final c = await pumpApp(tester);

    // Started from Help > Learn.
    c.read(routerProvider).go('/help/learn');
    await settle(tester);
    expect(
        find.byKey(ValueKey('guide-${kFirstSaleGuide.id}-done')), findsNothing);
    await tester.tap(find.text(kFirstSaleTitle));
    await settle(tester);

    expect(c.read(guideControllerProvider).running, isTrue);
    expectDotOn(tester, kTargetFirstProduct);
    expect(find.text(kFirstSaleStepProduct), findsOneWidget);
    expect(find.text(kGuideSkip), findsOneWidget);

    await tester.tap(target(kTargetFirstProduct));
    await settle(tester);
    expectDotOn(tester, kTargetOpenCart);
    expect(find.text(kFirstSaleStepCart), findsOneWidget);

    await tester.tap(target(kTargetOpenCart));
    await settle(tester);
    expectDotOn(tester, kTargetCheckout);
    expect(find.text(kFirstSaleStepCheckout), findsOneWidget);

    await tester.tap(target(kTargetCheckout));
    await settle(tester);
    expectDotOn(tester, kTargetConfirmCharge);
    expect(find.text(kFirstSaleStepConfirm), findsOneWidget);

    await tester.tap(target(kTargetConfirmCharge));
    await settle(tester, 20);

    // Done: the receipt, the tick and its line; no dot, no Skip.
    expect(c.read(routerProvider).routerDelegate.currentConfiguration.uri.path,
        startsWith('/receipt/'));
    expect(find.byKey(const ValueKey('guide-done-tick')), findsOneWidget);
    expect(find.text(kFirstSaleDone), findsOneWidget);
    expect(find.byType(GuideDot), findsNothing);
    expect(find.text(kGuideSkip), findsNothing);

    // A real order, in the sample shop.
    expect(await orderCount(tester), before + 1);
    expect(app.settings.get(kSampleShopKey), 'US');
    expect(app.settings.get(kGuidesDoneKey), [kFirstSaleGuide.id]);

    // The closing line goes by itself; then nothing of the guide is left.
    await tester.pump(kGuideOutcomeDuration);
    await settle(tester);
    expect(find.byKey(const ValueKey('guide-layer')), findsNothing);

    c.read(routerProvider).go('/help/learn');
    await settle(tester);
    expect(find.byKey(ValueKey('guide-${kFirstSaleGuide.id}-done')),
        findsOneWidget);
  });

  testWidgets('Skip is always there and ends the guide at once',
      (tester) async {
    await loadSample(tester);
    final c = await pumpApp(tester);
    expect(c.read(guideControllerProvider.notifier).start(kFirstSaleGuide),
        isTrue);
    await settle(tester);
    expect(find.byType(GuideDot), findsOneWidget);
    await tester.tap(find.text(kGuideSkip));
    await settle(tester);
    expect(find.byKey(const ValueKey('guide-layer')), findsNothing);
    expect(c.read(guideControllerProvider).done, isEmpty);
  });

  testWidgets(
      'a missing target hides the dot (the line and Skip stay), then the '
      'guide stops with a short line', (tester) async {
    await loadSample(tester);
    final c = await pumpApp(tester);
    c.read(guideControllerProvider.notifier).start(kFirstSaleGuide);
    await settle(tester);
    expect(find.byType(GuideDot), findsOneWidget);
    // Away from the sales screen: the product is not on screen.
    c.read(routerProvider).go('/orders');
    await settle(tester);
    expect(find.byType(GuideDot), findsNothing);
    expect(find.text(kFirstSaleStepProduct), findsOneWidget);
    expect(find.text(kGuideSkip), findsOneWidget);
    await tester.pump(kGuideTargetGrace);
    await settle(tester);
    expect(c.read(guideControllerProvider).running, isFalse);
    expect(find.text(kGuideStoppedMissing), findsOneWidget);
    expect(find.byType(GuideDot), findsNothing);
    await tester.pump(kGuideOutcomeDuration);
  });

  testWidgets(
      'a real shop with data: the guide refuses, explains, and no order is '
      'written', (tester) async {
    await tester.runAsync(() => seedProduct(app.db, sku: 'TEA', price: 10));
    await app.settings.put(kOnboardingCompleteKey, true);
    await app.settings.put(kGuideOfferKey, kGuideOfferAnswered);
    final c = await pumpApp(tester);
    c.read(routerProvider).go('/help/learn');
    await settle(tester);
    await tester.tap(find.text(kFirstSaleTitle));
    await settle(tester);
    expect(find.text(kGuideNeedsSampleTitle), findsOneWidget);
    await tester.tap(find.text(kGuideOk));
    await settle(tester);
    expect(c.read(guideControllerProvider).visible, isFalse);
    expect(find.byType(GuideDot), findsNothing);
    expect(app.settings.get(kSampleShopKey), isNull);
    expect(await orderCount(tester), 0);
    // Not even by hand: the controller itself refuses.
    expect(c.read(guideControllerProvider.notifier).start(kFirstSaleGuide),
        isFalse);
  });

  testWidgets(
      'an empty real shop goes in through the sample shop\'s own confirm; '
      'Cancel leaves it as it was', (tester) async {
    await app.settings.put(kOnboardingCompleteKey, true);
    await app.settings.put(kGuideOfferKey, kGuideOfferAnswered);
    final c = await pumpApp(tester);
    c.read(routerProvider).go('/help/learn');
    await settle(tester);
    await tester.tap(find.text(kFirstSaleTitle));
    await settle(tester);
    expect(find.text(kTrySampleConfirmTitle), findsOneWidget);
    expect(find.text(kOpenSampleShop), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await settle(tester);
    expect(c.read(guideControllerProvider).visible, isFalse);
    expect(app.settings.get(kSampleShopKey), isNull);
    expect(await orderCount(tester), 0);
  });

  testWidgets(
      'an empty real shop: Open sample shop, pick the country, and the guide '
      'starts there; its sale is a sample-shop order', (tester) async {
    await app.settings.put(kOnboardingCompleteKey, true);
    await app.settings.put(kGuideOfferKey, kGuideOfferAnswered);
    final c = await pumpApp(tester);
    c.read(routerProvider).go('/help/learn');
    await settle(tester);
    await tester.tap(find.text(kFirstSaleTitle));
    await settle(tester);
    await tester.tap(find.widgetWithText(FilledButton, kOpenSampleShop));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('sample-country-US')));
    await settle(tester);
    await tester.tap(find.widgetWithText(FilledButton, kOpenSampleShop));
    for (var i = 0; i < 100 && !c.read(guideControllerProvider).running; i++) {
      await settle(tester, 1);
    }
    await settle(tester);
    expect(app.settings.get(kSampleShopKey), 'US',
        reason: 'the sample flag is written before any sample data');
    expect(c.read(guideControllerProvider).running, isTrue);
    expectDotOn(tester, kTargetFirstProduct);

    await tester.tap(target(kTargetFirstProduct));
    await settle(tester);
    await tester.tap(target(kTargetOpenCart));
    await settle(tester);
    await tester.tap(target(kTargetCheckout));
    await settle(tester);
    await tester.tap(target(kTargetConfirmCharge));
    await settle(tester, 20);
    expect(find.text(kFirstSaleDone), findsOneWidget);
    expect(await orderCount(tester), kSampleOrderCount + 1);
    expect(app.settings.get(kSampleShopKey), 'US');
    await tester.pump(kGuideOutcomeDuration);
  });
}
