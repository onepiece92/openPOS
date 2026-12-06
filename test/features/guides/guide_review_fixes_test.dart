import 'dart:async' show unawaited;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'package:pos_app/app.dart' show routerProvider;
import 'package:pos_app/core/app_version.dart';
import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/core/whats_new/whats_new_dialog.dart'
    show whatsNewShowing;
import 'package:pos_app/features/guides/guide_controller.dart';
import 'package:pos_app/features/guides/guides_catalog.dart';
import 'package:pos_app/features/guides/presentation/guide_launcher.dart';
import 'package:pos_app/features/sample_shop/presentation/setup_choice.dart'
    show kOpenSampleShop;

import '../../layout/layout_support.dart';
import 'package:pos_app/features/guides/presentation/guide_target.dart';
import 'guide_app.dart';

/// Fixes from the review of the guides: one pulse ticker at a time, a
/// control off screen or under the keyboard is waited for (never a stop),
/// the line keeps above the keyboard, the first-run offer only after setup
/// and by where the user is, and the controller's listeners only while
/// Guides is on.
void main() {
  final app = GuideApp();
  setUp(() async {
    await app.setUp();
    guideOfferShowing.value = false;
    whatsNewShowing.value = false;
    // What's new already seen: these tests are about the guide offer.
    await app.settings.put(kWhatsNewSeenKey, kAppVersion);
  });

  const dot = ValueKey('guide-dot');
  Finder bubble() => find.byKey(const ValueKey('guide-bubble'));

  /// A soft keyboard [height] px tall, gone after the test.
  void keyboard(WidgetTester tester, double height) {
    tester.view.viewInsets = FakeViewPadding(bottom: height);
    addTearDown(tester.view.resetViewInsets);
  }

  /// The existing confirm, then the country picker: the US sample shop.
  Future<void> openSample(WidgetTester tester) async {
    await tester.tap(find.widgetWithText(FilledButton, kOpenSampleShop));
    await app.settle(tester);
    await tester.tap(find.byKey(const ValueKey('sample-country-US')));
    await app.settle(tester);
    await tester.tap(find.widgetWithText(FilledButton, kOpenSampleShop));
    for (var i = 0; i < 100 && app.settings.get(kSampleShopKey) == null; i++) {
      await app.settle(tester, 1);
    }
    await app.settle(tester, 20);
  }

  Future<void> setFeatures(Map<Feature, bool> on) =>
      app.settings.put(kFeaturesKey, {
        ...?(app.settings.get(kFeaturesKey) as Map?),
        for (final e in on.entries) e.key.name: e.value,
      });

  group('motion on', () {
    testWidgets(
        'a multi-step flow, away and back: the dot pulses each time, no '
        'ticker error', (tester) async {
      await app.loadSample(tester);
      final c = await app.pump(tester, reducedMotion: false);
      c.read(guideControllerProvider.notifier).start(kFirstSaleGuide);
      await app.settle(tester);
      expect(find.byKey(const ValueKey('guide-dot-pulse')), findsOneWidget);
      await tester.tap(guideTarget(kTargetFirstProduct).last);
      await app.settle(tester);
      await tester.tap(guideTarget(kTargetOpenCart).last);
      await app.settle(tester);
      expect(find.byKey(const ValueKey('guide-dot-pulse')), findsOneWidget);
      // Away: the checkout button is under another screen, no dot.
      unawaited(c.read(routerProvider).push('/settings'));
      await app.settle(tester);
      expect(find.byKey(dot), findsNothing);
      // And back: a new pulse.
      c.read(routerProvider).pop();
      await app.settle(tester);
      expect(find.byKey(const ValueKey('guide-dot-pulse')), findsOneWidget);
      expect(tester.takeException(), isNull);
      c.read(guideControllerProvider.notifier).skip();
      await app.settle(tester);
    });
  });

  group('a control off screen or under the keyboard is waited for', () {
    Future<ProviderContainer> closeDayAt(WidgetTester tester, Size size,
        {double textScale = 1.0}) async {
      await app.loadSample(tester);
      await setFeatures({Feature.endOfDay: true});
      final c = await app.pump(tester, size: size, textScale: textScale);
      c.read(routerProvider).go(kCloseDayGuide.startRoute);
      c.read(guideControllerProvider.notifier).start(kCloseDayGuide);
      await app.settle(tester);
      return c;
    }

    testWidgets(
        '360x640: Close day below the fold after opening: the guide waits '
        'with its line, then the dot once scrolled to', (tester) async {
      final c = await closeDayAt(tester, const Size(360, 640));
      await tester.tap(guideTarget(kTargetOpenTill).last);
      await app.settle(tester, 20);
      expect(c.read(guideControllerProvider).step, 1);
      await tester.pump(kGuideTargetGrace + const Duration(seconds: 1));
      await app.settle(tester);
      expect(c.read(guideControllerProvider).running, isTrue);
      expect(find.text(kCloseDayStepClose), findsOneWidget);
      expect(find.text(kGuideStoppedMissing), findsNothing);
      // The user scrolls (no ensureVisible): the dot comes back.
      await tester.enterText(
          find.widgetWithText(TextField, 'Counted cash'), '10');
      await tester.dragUntilVisible(guideTarget(kTargetCloseDay),
          find.byType(Scrollable).first, const Offset(0, -120));
      await app.settle(tester);
      expect(find.byKey(dot), findsOneWidget);
      c.read(guideControllerProvider.notifier).skip();
      await app.settle(tester);
    });

    testWidgets(
        '390x844 with a 300 px keyboard on step 2: still running after the '
        'grace time', (tester) async {
      final c = await closeDayAt(tester, kNormalScreen);
      await tester.tap(guideTarget(kTargetOpenTill).last);
      await app.settle(tester, 20);
      await tester.tap(find.widgetWithText(TextField, 'Counted cash'));
      keyboard(tester, 300);
      await app.settle(tester);
      await tester.pump(kGuideTargetGrace + const Duration(seconds: 1));
      await app.settle(tester);
      expect(c.read(guideControllerProvider).running, isTrue);
      expect(find.text(kGuideStoppedMissing), findsNothing);
      expect(tester.getRect(bubble()).bottom, lessThanOrEqualTo(844 - 300));
      c.read(guideControllerProvider.notifier).skip();
      await app.settle(tester);
    });

    testWidgets(
        '360x640 with a keyboard on step 1: the line stays, above the '
        'keyboard, and the guide does not stop', (tester) async {
      final c = await closeDayAt(tester, const Size(360, 640));
      await tester.tap(find.widgetWithText(TextField, 'Opening cash'));
      keyboard(tester, 300);
      await app.settle(tester);
      await tester.pump(kGuideTargetGrace + const Duration(seconds: 1));
      await app.settle(tester);
      expect(c.read(guideControllerProvider).running, isTrue);
      expect(find.text(kCloseDayStepOpen), findsOneWidget);
      expect(tester.getRect(bubble()).bottom, lessThanOrEqualTo(640 - 300));
      if (find.byKey(dot).evaluate().isNotEmpty) {
        expect(
            tester.getCenter(find.byKey(dot)).dy, lessThanOrEqualTo(640 - 300));
      }
      c.read(guideControllerProvider.notifier).skip();
      await app.settle(tester);
    });

    testWidgets('a control that is gone from the screen still stops it',
        (tester) async {
      final c = await closeDayAt(tester, kNormalScreen);
      c.read(routerProvider).go('/reports');
      await app.settle(tester);
      await tester.pump(kGuideTargetGrace + const Duration(seconds: 1));
      await app.settle(tester);
      expect(c.read(guideControllerProvider).running, isFalse);
      expect(find.text(kGuideStoppedMissing), findsOneWidget);
      await tester.pump(kGuideOutcomeDuration);
      await app.settle(tester);
    });

    /// Step 2 of Close the day with the keyboard up from "Counted cash":
    /// the lazy list may drop the Close day button (and its GuideTarget).
    Future<ProviderContainer> step2WithKeyboard(
        WidgetTester tester, Size size, double kb,
        {double textScale = 1.0, bool dropped = true}) async {
      final c = await closeDayAt(tester, size, textScale: textScale);
      await tester.tap(guideTarget(kTargetOpenTill).last);
      await app.settle(tester, 20);
      expect(c.read(guideControllerProvider).step, 1);
      // Scrolled just until the field shows, as a user would.
      await tester.dragUntilVisible(
          find.widgetWithText(TextField, 'Counted cash'),
          find.byType(Scrollable).first,
          const Offset(0, -60));
      await app.settle(tester);
      await tester.tap(find.widgetWithText(TextField, 'Counted cash'));
      keyboard(tester, kb);
      await app.settle(tester);
      // A look back up at the day's figures, keyboard still up: the Close
      // day button is now past the list's cache, so it is not built.
      // From the list's left edge: the guide's line may sit over its middle.
      await tester.dragFrom(
          Offset(6, tester.getCenter(find.byType(Scrollable).first).dy),
          const Offset(0, 350));
      await app.settle(tester);
      if (dropped) {
        expect(
            find.byType(GuideTarget, skipOffstage: false).evaluate().where(
                (e) => (e.widget as GuideTarget).id == kTargetCloseDay),
            isEmpty,
            reason: 'the button left the lazy list');
      }
      return c;
    }

    Future<void> expectStillWaiting(
        WidgetTester tester, ProviderContainer c) async {
      await tester.pump(kGuideTargetGrace + const Duration(seconds: 1));
      await app.settle(tester);
      expect(c.read(guideControllerProvider).running, isTrue);
      expect(find.text(kGuideStoppedMissing), findsNothing);
      expect(find.text(kCloseDayStepClose), findsOneWidget);
      c.read(guideControllerProvider.notifier).skip();
      await app.settle(tester);
    }

    testWidgets(
        '360x640, 280 px keyboard, looking back up: still waiting',
        (tester) async {
      // With this test's sample day the button stays inside the list's
      // cache here (the reviewer's day was longer): a regression check.
      final c = await step2WithKeyboard(tester, const Size(360, 640), 280,
          dropped: false);
      await expectStillWaiting(tester, c);
    });

    testWidgets(
        'the button dropped by the lazy list: 412x915 at 1.3x text, 320 px '
        'keyboard, still waiting', (tester) async {
      final c = await step2WithKeyboard(tester, const Size(412, 915), 320,
          textScale: 1.3);
      await expectStillWaiting(tester, c);
    });

    testWidgets(
        '390x844, 300 px keyboard, scrolled back to the top: still waiting',
        (tester) async {
      final c = await step2WithKeyboard(tester, kNormalScreen, 300);
      // From the list's left edge: the guide's line may sit over its middle.
      await tester.dragFrom(
          Offset(6, tester.getCenter(find.byType(Scrollable).first).dy),
          const Offset(0, 2000));
      await app.settle(tester);
      await expectStillWaiting(tester, c);
    });

    testWidgets(
        "a dialog over the step's screen still stops it after the grace "
        'time', (tester) async {
      final c = await closeDayAt(tester, kNormalScreen);
      final nav = c.read(routerProvider).routerDelegate.navigatorKey;
      unawaited(showDialog<void>(
          context: nav.currentContext!,
          builder: (_) => const AlertDialog(content: Text('Something else'))));
      await app.settle(tester);
      await tester.pump(kGuideTargetGrace + const Duration(seconds: 1));
      await app.settle(tester);
      expect(c.read(guideControllerProvider).running, isFalse);
      expect(find.text(kGuideStoppedMissing), findsOneWidget);
      await tester.pump(kGuideOutcomeDuration);
      await app.settle(tester);
    });
  });

  testWidgets(
      'Add a product at 360x640 with a keyboard: the line and the dot stay '
      'above the keyboard', (tester) async {
    await app.settings.put(kOnboardingCompleteKey, true);
    await app.settings.put(kGuideOfferKey, kGuideOfferAnswered);
    final c = await app.pump(tester, size: const Size(360, 640));
    c.read(routerProvider).go('/products/add');
    c.read(guideControllerProvider.notifier).start(kAddProductGuide);
    await app.settle(tester);
    expect(c.read(guideControllerProvider).step, 1);
    await tester.tap(find.widgetWithText(TextField, 'Product name *'));
    keyboard(tester, 300);
    await app.settle(tester);
    expect(bubble(), findsOneWidget);
    expect(tester.getRect(bubble()).bottom, lessThanOrEqualTo(640 - 300));
    if (find.byKey(dot).evaluate().isNotEmpty) {
      expect(
          tester.getCenter(find.byKey(dot)).dy, lessThanOrEqualTo(640 - 300));
    }
    await tester.pump(kGuideTargetGrace + const Duration(seconds: 1));
    await app.settle(tester);
    expect(c.read(guideControllerProvider).running, isTrue);
    c.read(guideControllerProvider.notifier).skip();
    await app.settle(tester);
  });

  group('the first-run offer', () {
    testWidgets(
        'an upgrader opening the sample shop from a guide in Learn: no '
        'offer over the running guide', (tester) async {
      await app.settings.put(kOnboardingCompleteKey, true);
      // An upgrade: the offer key was never set.
      final c = await app.pump(tester);
      c.read(routerProvider).go('/help/learn');
      await app.settle(tester);
      await tester.tap(find.text(kFirstSaleTitle));
      await app.settle(tester);
      await openSample(tester);
      expect(app.settings.get(kSampleShopKey), isNotNull);
      expect(c.read(guideControllerProvider).running, isTrue);
      expect(find.text(kGuideOfferTitle), findsNothing);
      expect(app.settings.get(kGuideOfferKey), isNull);
      c.read(guideControllerProvider.notifier).skip();
      await app.settle(tester);
    });

    testWidgets('an upgrader opening the sample shop from Settings: no offer',
        (tester) async {
      await app.settings.put(kOnboardingCompleteKey, true);
      final c = await app.pump(tester);
      c.read(routerProvider).go('/settings');
      await app.settle(tester);
      await tester.scrollUntilVisible(
          find.byKey(const ValueKey('try-sample-shop')), 200,
          scrollable: find.byType(Scrollable).first);
      await tester.tap(find.byKey(const ValueKey('try-sample-shop')));
      await app.settle(tester);
      await openSample(tester);
      expect(app.settings.get(kSampleShopKey), isNotNull);
      expect(find.text(kGuideOfferTitle), findsNothing);
      expect(app.settings.get(kGuideOfferKey), isNull);
    });

    test('the guide offered depends on where the user is', () {
      expect(firstRunGuideFor(inSampleShop: true), kFirstSaleGuide);
      expect(firstRunGuideFor(inSampleShop: false), kAddProductGuide);
      expect(firstRunGuideFor(inSampleShop: false).sampleShopOnly, isFalse);
    });

    testWidgets(
        'a real shop just set up: offered Add a product, which runs in the '
        'shop and never opens the sample shop', (tester) async {
      await app.settings.put(kOnboardingCompleteKey, true);
      await app.settings.put(kGuideOfferKey, kGuideOfferPending);
      final c = await app.pump(tester);
      expect(find.text(kGuideOfferTitle), findsOneWidget);
      expect(find.text(kGuideOfferBodyRealShop), findsOneWidget);
      expect(find.text(kGuideOfferWhere), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('guide-offer-yes')));
      await app.settle(tester);
      expect(c.read(guideControllerProvider).guide, kAddProductGuide);
      expect(find.text(kOpenSampleShop), findsNothing);
      expect(app.settings.get(kSampleShopKey), isNull);
      expect(app.settings.get(kGuideOfferKey), kGuideOfferAnswered);
      c.read(guideControllerProvider.notifier).skip();
      await app.settle(tester);
    });

    testWidgets('the sample shop just chosen: offered Make your first sale',
        (tester) async {
      await app.loadSample(tester, offer: kGuideOfferPending);
      final c = await app.pump(tester);
      expect(find.text(kGuideOfferTitle), findsOneWidget);
      expect(find.text(kGuideOfferBody), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('guide-offer-yes')));
      await app.settle(tester);
      expect(c.read(guideControllerProvider).guide, kFirstSaleGuide);
      c.read(guideControllerProvider.notifier).skip();
      await app.settle(tester);
    });
  });

  testWidgets(
      'Guides switched off mid-guide: the overlay goes and the controller '
      '(its listeners) is released', (tester) async {
    await app.loadSample(tester);
    final c = await app.pump(tester);
    c.read(guideControllerProvider.notifier).start(kFirstSaleGuide);
    await app.settle(tester);
    expect(find.byKey(const ValueKey('guide-layer')), findsOneWidget);
    await c.read(settingsProvider.notifier).setFeature(Feature.guides, false);
    await app.settle(tester);
    expect(find.byKey(const ValueKey('guide-layer')), findsNothing);
    expect(c.exists(guideControllerProvider), isFalse);
    expect(Hive.box<dynamic>('held_orders').isOpen, isTrue);
  });
}
