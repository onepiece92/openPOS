import 'dart:async' show unawaited;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pos_app/app.dart' show routerProvider;
import 'package:pos_app/core/app_version.dart';
import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/core/whats_new/whats_new_dialog.dart';
import 'package:pos_app/features/cart/domain/cart_item.dart';
import 'package:pos_app/features/cart/presentation/providers/cart_notifier.dart';
import 'package:pos_app/features/guides/guide_controller.dart';
import 'package:pos_app/features/guides/guides_catalog.dart';
import 'package:pos_app/features/guides/presentation/guide_launcher.dart';

import 'guide_app.dart';

/// Guides switched off during setup and on later in Features: the
/// first-run offer (left pending by setup) comes once, the next time the
/// sales screen opens, under the same guards as right after setup.
void main() {
  final app = GuideApp();
  setUp(() async {
    await app.setUp();
    guideOfferShowing.value = false;
    whatsNewShowing.value = false;
    // A real shop just set up with Guides off: the offer is pending.
    await app.settings.put(kOnboardingCompleteKey, true);
    await app.settings.put(kWhatsNewSeenKey, kAppVersion);
    await app.settings.put(kGuideOfferKey, kGuideOfferPending);
    await app.settings.put(kFeaturesKey, {Feature.guides.name: false});
  });

  Finder offer() => find.text(kGuideOfferTitle);

  /// Features, Guides on, back to the sales screen (as the side menu does).
  Future<void> turnGuidesOnAndGoBack(
      WidgetTester tester, ProviderContainer c) async {
    c.read(routerProvider).go('/features');
    await app.settle(tester);
    await c.read(settingsProvider.notifier).setFeature(Feature.guides, true);
    await app.settle(tester);
    c.read(routerProvider).go('/pos');
    await app.settle(tester);
  }

  Future<void> revisitPos(WidgetTester tester, ProviderContainer c) async {
    c.read(routerProvider).go('/orders');
    await app.settle(tester);
    c.read(routerProvider).go('/pos');
    await app.settle(tester);
  }

  testWidgets(
      'off at setup: no offer; on later: it comes once on the sales screen; '
      'Not now is final, also after switching Guides off and on',
      (tester) async {
    final c = await app.pump(tester);
    expect(offer(), findsNothing);
    expect(app.settings.get(kGuideOfferKey), kGuideOfferPending);

    await turnGuidesOnAndGoBack(tester, c);
    expect(offer(), findsOneWidget);
    expect(find.text(kGuideOfferBodyRealShop), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('guide-offer-no')));
    await app.settle(tester);
    expect(offer(), findsNothing);
    expect(app.settings.get(kGuideOfferKey), kGuideOfferAnswered);

    await revisitPos(tester, c);
    expect(offer(), findsNothing);
    await c.read(settingsProvider.notifier).setFeature(Feature.guides, false);
    await app.settle(tester);
    await turnGuidesOnAndGoBack(tester, c);
    expect(offer(), findsNothing);
  });

  testWidgets('Show me starts the guide for where the user is, once',
      (tester) async {
    final c = await app.pump(tester);
    await turnGuidesOnAndGoBack(tester, c);
    await tester.tap(find.byKey(const ValueKey('guide-offer-yes')));
    await app.settle(tester);
    expect(c.read(guideControllerProvider).guide,
        firstRunGuideFor(inSampleShop: false));
    expect(app.settings.get(kGuideOfferKey), kGuideOfferAnswered);
    c.read(guideControllerProvider.notifier).skip();
    await app.settle(tester);
    await revisitPos(tester, c);
    expect(offer(), findsNothing);
  });

  testWidgets(
      'mid-sale (cart not empty): not offered; it waits for an empty cart',
      (tester) async {
    final c = await app.pump(tester);
    c.read(cartProvider.notifier).restoreItem(CartItem(
        productId: 1,
        name: 'TEA',
        unitPrice: 10,
        quantity: 1,
        isTaxable: true));
    await turnGuidesOnAndGoBack(tester, c);
    expect(offer(), findsNothing);
    expect(app.settings.get(kGuideOfferKey), kGuideOfferPending);
    expect(guideOfferShowing.value, isFalse);

    c.read(cartProvider.notifier).clear();
    await revisitPos(tester, c);
    expect(offer(), findsOneWidget);
  });

  testWidgets('a dialog over the sales screen: not offered over it',
      (tester) async {
    final c = await app.pump(tester);
    c.read(routerProvider).go('/features');
    await app.settle(tester);
    await c.read(settingsProvider.notifier).setFeature(Feature.guides, true);
    await app.settle(tester);
    c.read(routerProvider).go('/pos');
    // The sales screen is built; its offer check runs after the next frame.
    await tester.pump();
    final nav = c.read(routerProvider).routerDelegate.navigatorKey;
    unawaited(showDialog<void>(
        context: nav.currentContext!,
        builder: (_) => const AlertDialog(content: Text('Something else'))));
    await app.settle(tester);
    expect(find.text('Something else'), findsOneWidget);
    expect(offer(), findsNothing);
    expect(app.settings.get(kGuideOfferKey), kGuideOfferPending);
  });

  testWidgets(
      "Guides on and What's new due at launch: What's new first, then the "
      'offer, never both at once', (tester) async {
    await app.settings.delete(kWhatsNewSeenKey);
    await app.settings.put(kFeaturesKey, {Feature.guides.name: true});
    await app.pump(tester);
    expect(find.text(kWhatsNewGotIt), findsOneWidget);
    expect(offer(), findsNothing);
    await tester.tap(find.text(kWhatsNewGotIt));
    await app.settle(tester);
    expect(offer(), findsOneWidget);
  });
}
