import 'dart:async' show unawaited;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'package:pos_app/app.dart' show routerProvider;
import 'package:pos_app/core/app_version.dart';
import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/core/whats_new/whats_new_dialog.dart';
import 'package:pos_app/features/cart/domain/cart_item.dart';
import 'package:pos_app/features/cart/presentation/providers/cart_notifier.dart';
import 'package:pos_app/features/guides/guide_controller.dart';
import 'package:pos_app/features/guides/presentation/guide_launcher.dart';
import 'package:pos_app/features/usage/data/usage_counter.dart';
import 'package:pos_app/features/usage/presentation/usage_host.dart';
import 'package:pos_app/features/usage/usage_constants.dart';

import 'guide_app.dart';

/// The first-run guide offer, left for later (mid-sale, or a dialog open),
/// does not hold back the usage disclosure; the two never show at the
/// same time.
void main() {
  final app = GuideApp();
  setUp(() async {
    await app.setUp();
    await Hive.openBox<dynamic>(kUsageBoxName, bytes: Uint8List(0));
    guideOfferShowing.value = false;
    guideOfferDeferred.value = false;
    usageDisclosureShowing.value = false;
    whatsNewShowing.value = false;
    // A real shop just set up with Guides on: the offer is pending.
    await app.settings.put(kOnboardingCompleteKey, true);
    await app.settings.put(kWhatsNewSeenKey, kAppVersion);
    await app.settings.put(kGuideOfferKey, kGuideOfferPending);
    await app.settings.put(kFeaturesKey, {
      Feature.guides.name: true,
      Feature.usageCounting.name: true,
    });
  });

  Finder offer() => find.text(kGuideOfferTitle);
  Finder disclosure() => find.text(kUsageDisclosureText);

  void addTea(ProviderContainer c) =>
      c.read(cartProvider.notifier).restoreItem(CartItem(
          productId: 1,
          name: 'TEA',
          unitPrice: 10,
          quantity: 1,
          isTaxable: true));

  /// Lets the snackbars and the counter's save run out before the test ends.
  Future<void> drain(WidgetTester tester) async {
    await tester.pump(kUsageDisclosureDuration);
    await app.settle(tester);
    await tester.pump(const Duration(minutes: 1));
    await app.settle(tester);
  }

  Future<void> revisitPos(WidgetTester tester, ProviderContainer c) async {
    c.read(routerProvider).go('/orders');
    await app.settle(tester);
    c.read(routerProvider).go('/pos');
    await app.settle(tester);
  }

  testWidgets(
      'always mid-sale: the disclosure still shows; the offer waits for it '
      'to close, then comes on an empty cart', (tester) async {
    final c =
        await app.pump(tester, size: const Size(480, 900), before: addTea);
    expect(offer(), findsNothing, reason: 'never mid-sale');
    expect(app.settings.get(kGuideOfferKey), kGuideOfferPending);
    expect(disclosure(), findsOneWidget,
        reason: 'a deferred offer does not hold it back');

    // The cart empties and the sales screen opens again while the
    // disclosure is still up: no offer over it.
    c.read(cartProvider.notifier).clear();
    await revisitPos(tester, c);
    expect(disclosure(), findsOneWidget);
    expect(offer(), findsNothing, reason: 'never at the same time');
    expect(c.read(guideControllerProvider).running, isFalse);

    // Once it closes, the offer comes.
    await tester.pump(kUsageDisclosureDuration);
    await app.settle(tester, 20);
    expect(disclosure(), findsNothing);
    expect(offer(), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('guide-offer-no')));
    await app.settle(tester);
    expect(app.settings.get(kGuideOfferKey), kGuideOfferAnswered);
    await drain(tester);
  });

  testWidgets(
      'the app torn down while the disclosure shows (an offer waiting on '
      'it): no flag is left set, and the next app offers the guide',
      (tester) async {
    final c =
        await app.pump(tester, size: const Size(480, 900), before: addTea);
    expect(disclosure(), findsOneWidget);
    expect(guideOfferDeferred.value, isTrue);
    c.read(cartProvider.notifier).clear();
    await revisitPos(tester, c);
    expect(guideOfferShowing.value, isTrue, reason: 'the offer is waiting');

    // The whole app goes (a restore or reset swaps it) with the snackbar
    // still up.
    await tester.pumpWidget(const SizedBox());
    await app.settle(tester);
    expect(usageDisclosureShowing.value, isFalse);
    expect(guideOfferShowing.value, isFalse, reason: 'the wait ended');
    expect(guideOfferDeferred.value, isFalse);

    // A new app: the offer comes, not held up by a stale flag.
    await app.pump(tester, size: const Size(480, 900));
    expect(offer(), findsOneWidget);
    expect(disclosure(), findsNothing);
    await tester.tap(find.byKey(const ValueKey('guide-offer-no')));
    await app.settle(tester);
    expect(app.settings.get(kGuideOfferKey), kGuideOfferAnswered);
    await drain(tester);
  });

  testWidgets(
      'a dialog over the sales screen: the offer is left for later and the '
      'disclosure still shows', (tester) async {
    // Guides and Usage counting both off at launch: nothing to offer or
    // disclose yet.
    await app.settings.put(kFeaturesKey, {
      Feature.guides.name: false,
      Feature.usageCounting.name: false,
    });
    final c = await app.pump(tester, size: const Size(480, 900));
    final settings = c.read(settingsProvider.notifier);
    c.read(routerProvider).go('/features');
    await app.settle(tester);
    await settings.setFeature(Feature.guides, true);
    await app.settle(tester);
    c.read(routerProvider).go('/pos');
    // The sales screen is built; its offer check runs after the next frame,
    // with a dialog over it by then.
    await tester.pump();
    final nav = c.read(routerProvider).routerDelegate.navigatorKey;
    unawaited(showDialog<void>(
        context: nav.currentContext!,
        builder: (_) => const AlertDialog(content: Text('Something else'))));
    await app.settle(tester);
    expect(offer(), findsNothing);
    expect(app.settings.get(kGuideOfferKey), kGuideOfferPending);

    await settings.setFeature(Feature.usageCounting, true);
    await app.settle(tester);
    expect(disclosure(), findsOneWidget,
        reason: 'a deferred offer does not hold it back');
    expect(offer(), findsNothing);
    await drain(tester);
  });

  testWidgets(
      'not left for later (an empty cart): the offer still goes first and '
      'the disclosure waits for its answer', (tester) async {
    await app.pump(tester, size: const Size(480, 900));
    expect(offer(), findsOneWidget);
    expect(disclosure(), findsNothing);
    await tester.tap(find.byKey(const ValueKey('guide-offer-no')));
    await app.settle(tester);
    await tester.pump(const Duration(milliseconds: 800));
    expect(disclosure(), findsOneWidget);
    await drain(tester);
  });
}
