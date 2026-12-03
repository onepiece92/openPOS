import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pos_app/app.dart' show routerProvider;
import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/core/theme/app_theme.dart';
import 'package:pos_app/features/guides/guide_controller.dart';
import 'package:pos_app/features/guides/guides_catalog.dart';
import 'package:pos_app/features/guides/presentation/guide_host.dart';
import 'package:pos_app/features/guides/presentation/guide_launcher.dart';
import 'package:pos_app/features/guides/presentation/guides_section.dart';

import 'guide_app.dart';

/// The overlay: zero cost when idle, the pulse and reduced motion, the
/// screen-reader label, the first-run offer, and the Features switch.
void main() {
  final app = GuideApp();
  setUp(app.setUp);

  Finder layer() => find.byKey(const ValueKey('guide-layer'));

  group('cost', () {
    testWidgets('no guide running: no overlay and no ticker in the tree',
        (tester) async {
      await app.loadSample(tester);
      await app.pump(tester, reducedMotion: false);
      expect(find.byType(GuideHost), findsOneWidget);
      expect(layer(), findsNothing);
      expect(find.byType(GuideDot), findsNothing);
      expect(tester.binding.transientCallbackCount, 0,
          reason: 'nothing animates on an idle sales screen');
    });
  });

  group('motion', () {
    testWidgets('motion allowed: the dot pulses (brand orange)',
        (tester) async {
      await app.loadSample(tester);
      final c = await app.pump(tester, reducedMotion: false);
      c.read(guideControllerProvider.notifier).start(kFirstSaleGuide);
      await app.settle(tester);
      expect(find.byKey(const ValueKey('guide-dot-pulse')), findsOneWidget);
      expect(find.byKey(const ValueKey('guide-dot-still')), findsNothing);
      expect(tester.binding.transientCallbackCount, greaterThan(0));
      expect(AppTheme.brandOrange, const Color(0xFFFF6600));
      // Skip: the ticker goes with the layer.
      await tester.tap(find.text(kGuideSkip));
      await app.settle(tester);
      expect(layer(), findsNothing);
      expect(tester.binding.transientCallbackCount, 0);
    });

    testWidgets('reduced motion: a still ring, no animation at all',
        (tester) async {
      await app.loadSample(tester);
      final c = await app.pump(tester);
      c.read(guideControllerProvider.notifier).start(kFirstSaleGuide);
      await app.settle(tester);
      expect(find.byKey(const ValueKey('guide-dot-still')), findsOneWidget);
      expect(find.byKey(const ValueKey('guide-dot-pulse')), findsNothing);
      expect(tester.binding.transientCallbackCount, 0);
      expect(tester.hasRunningAnimations, isFalse);
      c.read(guideControllerProvider.notifier).skip();
      await app.settle(tester);
    });
  });

  testWidgets('screen readers hear the step from the dot', (tester) async {
    final handle = tester.ensureSemantics();
    await app.loadSample(tester);
    final c = await app.pump(tester);
    c.read(guideControllerProvider.notifier).start(kFirstSaleGuide);
    await app.settle(tester);
    expect(
        tester.getSemantics(find.byType(GuideDot)),
        matchesSemantics(
          label: 'Guide, step 1 of 4: $kFirstSaleStepProduct',
          isLiveRegion: true,
        ));
    expect(find.bySemanticsLabel(kGuideSkipHint), findsOneWidget);
    c.read(guideControllerProvider.notifier).skip();
    await app.settle(tester);
    handle.dispose();
  });

  group('first-run offer', () {
    testWidgets('shown once after setup; Not now is final and starts nothing',
        (tester) async {
      await app.loadSample(tester, offer: kGuideOfferPending);
      final c = await app.pump(tester);
      expect(find.text(kGuideOfferTitle), findsOneWidget);
      expect(guideOfferShowing.value, isTrue,
          reason: 'the usage disclosure waits for it');
      await tester.tap(find.text(kGuideOfferNo));
      await app.settle(tester);
      expect(find.text(kGuideOfferTitle), findsNothing);
      expect(guideOfferShowing.value, isFalse);
      expect(app.settings.get(kGuideOfferKey), kGuideOfferAnswered);
      expect(c.read(guideControllerProvider).visible, isFalse);

      // The sales screen again (a new launch): no offer.
      c.read(routerProvider).go('/orders');
      await app.settle(tester);
      c.read(routerProvider).go('/pos');
      await app.settle(tester);
      expect(find.text(kGuideOfferTitle), findsNothing);
    });

    testWidgets('Show me starts the guide in the sample shop', (tester) async {
      await app.loadSample(tester, offer: kGuideOfferPending);
      final c = await app.pump(tester);
      await tester.tap(find.text(kGuideOfferYes));
      await app.settle(tester);
      expect(app.settings.get(kGuideOfferKey), kGuideOfferAnswered);
      expect(c.read(guideControllerProvider).running, isTrue);
      expect(find.byType(GuideDot), findsOneWidget);
      c.read(guideControllerProvider.notifier).skip();
      await app.settle(tester);
    });

    testWidgets('an upgrade (no offer key) is never offered', (tester) async {
      await app.loadSample(tester);
      await app.settings.delete(kGuideOfferKey);
      await app.pump(tester);
      expect(find.text(kGuideOfferTitle), findsNothing);
      expect(app.settings.get(kGuideOfferKey), isNull);
    });
  });

  testWidgets(
      'Guides off: no offer, no Learn entry, no overlay, controller never '
      'built', (tester) async {
    await app.loadSample(tester, offer: kGuideOfferPending);
    await app.settings.put(kFeaturesKey, {Feature.guides.name: false});
    final c = await app.pump(tester);
    expect(find.text(kGuideOfferTitle), findsNothing);
    expect(guideOfferShowing.value, isFalse);
    expect(app.settings.get(kGuideOfferKey), kGuideOfferPending,
        reason: 'not answered: nothing was shown');
    expect(layer(), findsNothing);
    expect(find.byType(GuideDot), findsNothing);

    c.read(routerProvider).go('/help/learn');
    await app.settle(tester);
    // Built (zero size), but empty.
    expect(find.byType(GuidesSection, skipOffstage: false), findsOneWidget);
    expect(find.byKey(const ValueKey('guides-section')), findsNothing);
    expect(find.text(kFirstSaleTitle), findsNothing);
    expect(find.text(kGuidesHeading), findsNothing);

    expect(c.exists(guideControllerProvider), isFalse,
        reason: 'nothing of guides is initialised');
  });

  testWidgets('Guides on: listed in Help > Learn, above the articles',
      (tester) async {
    await app.loadSample(tester);
    final c = await app.pump(tester);
    c.read(routerProvider).go('/help/learn');
    await app.settle(tester);
    expect(find.text(kGuidesHeading), findsOneWidget);
    expect(find.text(kFirstSaleTitle), findsOneWidget);
    expect(tester.getRect(find.text(kFirstSaleTitle)).top,
        lessThan(tester.getRect(find.text('Setting up your store')).top));
  });
}
