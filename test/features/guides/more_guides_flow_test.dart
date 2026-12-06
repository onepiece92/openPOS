import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'package:pos_app/app.dart' show routerProvider;
import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/features/cart/presentation/providers/cart_notifier.dart';
import 'package:pos_app/features/guides/guide_controller.dart';
import 'package:pos_app/features/guides/guides_catalog.dart';
import 'package:pos_app/features/guides/presentation/guide_host.dart';

import '../../_support/sales.dart';
import 'guide_app.dart';

/// "Add a product", "Hold and reopen a ticket" and "Close the day" through
/// the whole app: the dot on each real control in turn, and the task
/// really done at the end.
void main() {
  final app = GuideApp();
  setUp(app.setUp);

  // The test font draws every glyph a full em wide, so the product list's
  // SKU line and the held-tickets bar overflow at 390 px in tests only.
  const kWideRows = Size(480, 900);

  ProviderContainer? container;
  GuideState state() => container!.read(guideControllerProvider);

  /// The dot is on (the last on-screen of) [id]'s controls.
  void expectDotOn(WidgetTester tester, String id) {
    final t = guideTarget(id);
    expect(t, findsWidgets, reason: id);
    final rect = tester.getRect(t.last);
    final dot = find.byKey(const ValueKey('guide-dot'));
    expect(dot, findsOneWidget, reason: 'dot for $id');
    expect((tester.getCenter(dot) - rect.topRight).distance,
        lessThanOrEqualTo(kGuideRingRadius),
        reason: id);
  }

  Future<void> openLearnAndStart(WidgetTester tester, String title) async {
    container!.read(routerProvider).go('/help/learn');
    await app.settle(tester);
    await tester.scrollUntilVisible(find.text(title), 200,
        scrollable: find.byType(Scrollable).first);
    await tester.tap(find.text(title));
    await app.settle(tester);
  }

  Future<void> setFeatures(Map<Feature, bool> on) =>
      app.settings.put(kFeaturesKey, {
        ...?(app.settings.get(kFeaturesKey) as Map?),
        for (final e in on.entries) e.key.name: e.value,
      });

  Future<int> productCount(WidgetTester tester) async =>
      (await tester.runAsync(() => app.db.select(app.db.products).get()))!
          .length;

  group('Add a product', () {
    testWidgets(
        'runs in a real shop: Add product, name and price, save: a real '
        'product, ticked', (tester) async {
      await app.settings.put(kOnboardingCompleteKey, true);
      await app.settings.put(kGuideOfferKey, kGuideOfferAnswered);
      container = await app.pump(tester, size: kWideRows);
      await openLearnAndStart(tester, kAddProductTitle);
      expect(state().running, isTrue, reason: 'no sample shop needed');
      expect(app.settings.get(kSampleShopKey), isNull);

      // An empty shop: the empty state's own button.
      expectDotOn(tester, kTargetAddProduct);
      expect(find.text(kAddProductStepOpen), findsOneWidget);
      await tester.tap(guideTarget(kTargetAddProduct).last);
      await app.settle(tester);

      expectDotOn(tester, kTargetSaveProduct);
      expect(find.text(kAddProductStepSave), findsOneWidget);
      await tester.enterText(
          find.widgetWithText(TextField, 'Product name *'), 'Lemonade');
      await tester.enterText(
          find.widgetWithText(TextField, 'Selling price *'), '3');
      await app.settle(tester);
      await tester.tap(guideTarget(kTargetSaveProduct).last);
      await app.settle(tester, 20);

      expect(find.byKey(const ValueKey('guide-done-tick')), findsOneWidget);
      expect(find.text(kAddProductDone), findsOneWidget);
      expect(await productCount(tester), 1);
      expect(app.settings.get(kGuidesDoneKey), [kAddProductGuide.id]);
      await tester.pump(kGuideOutcomeDuration);
      await app.settle(tester);
    });

    testWidgets('going back without saving is not done: the dot goes back',
        (tester) async {
      await tester.runAsync(() => seedProduct(app.db, sku: 'TEA', price: 2));
      await app.settings.put(kOnboardingCompleteKey, true);
      await app.settings.put(kGuideOfferKey, kGuideOfferAnswered);
      container = await app.pump(tester);
      container!.read(guideControllerProvider.notifier).start(kAddProductGuide);
      container!.read(routerProvider).go('/products');
      await app.settle(tester);
      // A shop with products: the floating button.
      expectDotOn(tester, kTargetAddProduct);
      await tester.tap(guideTarget(kTargetAddProduct).last);
      await app.settle(tester);
      expectDotOn(tester, kTargetSaveProduct);
      container!.read(routerProvider).pop();
      await app.settle(tester);
      expect(state().running, isTrue);
      expectDotOn(tester, kTargetAddProduct);
      expect(await productCount(tester), 1);
      container!.read(guideControllerProvider.notifier).skip();
      await app.settle(tester);
    });
  });

  group('Hold and reopen a ticket', () {
    testWidgets(
        'in the sample shop: a product, Save, the bar, the ticket: held and '
        'back in the cart', (tester) async {
      await app.loadSample(tester);
      container = await app.pump(tester, size: kWideRows);
      final heldBefore = Hive.box<dynamic>('held_orders').length;
      await openLearnAndStart(tester, kHoldTicketTitle);
      expect(state().running, isTrue);

      expectDotOn(tester, kTargetFirstProduct);
      expect(find.text(kHoldTicketStepProduct), findsOneWidget);
      await tester.tap(guideTarget(kTargetFirstProduct).last);
      await app.settle(tester);

      expectDotOn(tester, kTargetHoldTicket);
      expect(find.text(kHoldTicketStepSave), findsOneWidget);
      await tester.tap(guideTarget(kTargetHoldTicket).last);
      await app.settle(tester);
      expect(container!.read(cartProvider), isEmpty, reason: 'held');
      expect(Hive.box<dynamic>('held_orders').length, greaterThan(heldBefore));

      expectDotOn(tester, kTargetHeldBar);
      expect(find.text(kHoldTicketStepResume), findsOneWidget);
      await tester.tap(guideTarget(kTargetHeldBar).last);
      await app.settle(tester);
      // The sheet is open: the dot moved onto the ticket in it.
      expectDotOn(tester, kTargetHeldTicket);
      await tester.tap(guideTarget(kTargetHeldTicket).last);
      await app.settle(tester, 20);

      expect(find.byKey(const ValueKey('guide-done-tick')), findsOneWidget);
      expect(find.text(kHoldTicketDone), findsOneWidget);
      expect(container!.read(cartProvider), isNotEmpty);
      expect(container!.read(cartSessionProvider).heldTicketId, isNotNull);
      expect(app.settings.get(kSampleShopKey), isNotNull);
      await tester.pump(kGuideOutcomeDuration);
      await app.settle(tester);
    });

    testWidgets('a real shop: refused by the controller', (tester) async {
      await app.settings.put(kOnboardingCompleteKey, true);
      container = await app.pump(tester);
      expect(
          container!
              .read(guideControllerProvider.notifier)
              .start(kHoldTicketGuide),
          isFalse);
    });

    testWidgets('Held tickets off: listed as needing it, cannot start',
        (tester) async {
      await app.loadSample(tester);
      await setFeatures({Feature.heldTickets: false});
      container = await app.pump(tester);
      container!.read(routerProvider).go('/help/learn');
      await app.settle(tester);
      await tester.scrollUntilVisible(
          find.byKey(ValueKey('guide-${kHoldTicketGuide.id}-needs')), 200,
          scrollable: find.byType(Scrollable).first);
      expect(find.text(guideNeedsLine(Feature.heldTickets)), findsOneWidget);
      await tester.tap(find.text(kHoldTicketTitle));
      await app.settle(tester);
      expect(state().visible, isFalse);
      expect(
          container!
              .read(guideControllerProvider.notifier)
              .start(kHoldTicketGuide),
          isFalse);
    });
  });

  group('Close the day', () {
    Future<int> closedDays(WidgetTester tester) async =>
        (await tester.runAsync(() => (app.db.select(app.db.shifts)
                  ..where((s) => s.closedAt.isNotNull()))
                .get()))!
            .length;

    testWidgets(
        'in the sample shop: open the till, count, close, confirm: the day '
        'is closed', (tester) async {
      await app.loadSample(tester);
      await setFeatures({Feature.endOfDay: true});
      container = await app.pump(tester);
      await openLearnAndStart(tester, kCloseDayTitle);
      expect(state().running, isTrue);

      expectDotOn(tester, kTargetOpenTill);
      expect(find.text(kCloseDayStepOpen), findsOneWidget);
      await tester.tap(guideTarget(kTargetOpenTill).last);
      await app.settle(tester, 20);

      // The step's line (its button may be below the fold here).
      expect(state().step, 1);
      expect(find.text(kCloseDayStepClose), findsOneWidget);
      await tester.enterText(
          find.widgetWithText(TextField, 'Counted cash'), '10');
      await app.settle(tester);
      // Scrolled to the way a user would (the guide waits meanwhile).
      await tester.dragUntilVisible(guideTarget(kTargetCloseDay),
          find.byType(Scrollable).first, const Offset(0, -120));
      await app.settle(tester);
      expectDotOn(tester, kTargetCloseDay);
      await tester.tap(guideTarget(kTargetCloseDay).last);
      await app.settle(tester, 20);
      // The confirm dialog: the dot is on its button.
      expectDotOn(tester, kTargetConfirmClose);
      await tester.tap(guideTarget(kTargetConfirmClose).last);
      await app.settle(tester, 30);

      expect(find.byKey(const ValueKey('guide-done-tick')), findsOneWidget);
      expect(find.text(kCloseDayDone), findsOneWidget);
      expect(await closedDays(tester), 1);
      expect(app.settings.get(kSampleShopKey), isNotNull);
      await tester.pump(kGuideOutcomeDuration);
      await app.settle(tester);
    });

    testWidgets(
        'End-of-day close off: Learn says it is needed and the guide cannot '
        'start; no dot', (tester) async {
      await app.loadSample(tester);
      await setFeatures({Feature.endOfDay: false});
      container = await app.pump(tester);
      container!.read(routerProvider).go('/help/learn');
      await app.settle(tester);
      await tester.scrollUntilVisible(
          find.byKey(ValueKey('guide-${kCloseDayGuide.id}-needs')), 200,
          scrollable: find.byType(Scrollable).first);
      expect(find.text(guideNeedsLine(Feature.endOfDay)), findsOneWidget);
      await tester.tap(find.text(kCloseDayTitle));
      await app.settle(tester);
      expect(state().visible, isFalse);
      expect(find.byKey(const ValueKey('guide-dot')), findsNothing);
      expect(
          container!
              .read(guideControllerProvider.notifier)
              .start(kCloseDayGuide),
          isFalse);
    });

    testWidgets(
        'End-of-day close switched off mid-guide: it stops with a line, no '
        'dot left', (tester) async {
      await app.loadSample(tester);
      await setFeatures({Feature.endOfDay: true});
      container = await app.pump(tester);
      await openLearnAndStart(tester, kCloseDayTitle);
      expectDotOn(tester, kTargetOpenTill);
      await container!
          .read(settingsProvider.notifier)
          .setFeature(Feature.endOfDay, false);
      await app.settle(tester);
      expect(state().running, isFalse);
      expect(
          find.text(guideStoppedFeatureOff(Feature.endOfDay)), findsOneWidget);
      expect(find.byKey(const ValueKey('guide-dot')), findsNothing);
      expect(await closedDays(tester), 0);
      await tester.pump(kGuideOutcomeDuration);
      await app.settle(tester);
    });
  });
}
