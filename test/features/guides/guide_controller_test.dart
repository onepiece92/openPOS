import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/features/guides/guide.dart';
import 'package:pos_app/features/guides/guide_controller.dart';
import 'package:pos_app/features/guides/guides_catalog.dart';

import '../../_support/temp_hive.dart';

/// The guide controller on its own: steps follow the app's state, Skip,
/// finishing, what is stored, the sample-shop guard, the missing-target
/// rule and the Features switch.
void main() {
  late Box<dynamic> box;

  setUp(() async {
    box = await openTempSettingsBox();
    await box.put(kOnboardingCompleteKey, true);
  });

  ProviderContainer container({bool sample = true, bool guidesOn = true}) {
    if (sample) box.put(kSampleShopKey, 'US');
    box.put(kFeaturesKey, {Feature.guides.name: guidesOn});
    final c = ProviderContainer(
        overrides: [settingsBoxProvider.overrideWithValue(box)]);
    addTearDown(c.dispose);
    // The overlay host keeps the (auto-dispose) controller in the app.
    c.listen(guideControllerProvider, (_, __) {});
    return c;
  }

  GuideController ctrl(ProviderContainer c) =>
      c.read(guideControllerProvider.notifier);
  GuideState state(ProviderContainer c) => c.read(guideControllerProvider);

  const pos = GuideWorld(location: '/pos');
  const posWithItem = GuideWorld(location: '/pos', cartItems: 1);
  const cart = GuideWorld(location: '/cart', cartItems: 1);
  const payment = GuideWorld(location: '/payment', cartItems: 1);
  // Placing the order clears the cart before the receipt opens.
  const paymentPaid = GuideWorld(location: '/payment');
  const receipt = GuideWorld(location: '/receipt/31');

  group('steps', () {
    test('each real result moves the dot on, in order', () {
      final c = container();
      expect(ctrl(c).start(kFirstSaleGuide), isTrue);
      final targets = <String?>[];
      for (final w in [pos, posWithItem, cart, payment]) {
        ctrl(c).observe(w);
        targets.add(state(c).currentStep?.targets.last);
      }
      expect(targets, [
        kTargetFirstProduct,
        kTargetOpenCart,
        kTargetCheckout,
        kTargetConfirmCharge,
      ]);
    });

    test('going back a screen moves the dot back a step', () {
      final c = container();
      ctrl(c)
        ..start(kFirstSaleGuide)
        ..observe(cart);
      expect(state(c).currentStep!.targets.last, kTargetCheckout);
      ctrl(c).observe(posWithItem);
      expect(state(c).currentStep!.targets.last, kTargetOpenCart);
      ctrl(c).observe(pos); // cart cleared
      expect(state(c).currentStep!.targets.last, kTargetFirstProduct);
    });

    test('a step done another way still counts (a full cart from before)', () {
      final c = container();
      ctrl(c)
        ..start(kFirstSaleGuide)
        ..observe(posWithItem);
      expect(state(c).step, 1);
    });

    test('the cart clearing at payment does not send the dot back', () {
      final c = container();
      ctrl(c)
        ..start(kFirstSaleGuide)
        ..observe(payment)
        ..observe(paymentPaid);
      expect(state(c).currentStep!.targets.last, kTargetConfirmCharge);
    });
  });

  group('finishing', () {
    test('the receipt completes the guide: tick line, and it is stored',
        () async {
      final c = container();
      ctrl(c)
        ..start(kFirstSaleGuide)
        ..observe(payment)
        ..observe(receipt);
      final s = state(c);
      expect(s.running, isFalse);
      expect(s.outcome!.kind, GuideOutcomeKind.done);
      expect(s.outcome!.text, kFirstSaleDone);
      expect(s.done, {kFirstSaleGuide.id});
      await Future<void>.delayed(Duration.zero);
      expect(box.get(kGuidesDoneKey), [kFirstSaleGuide.id]);
    });

    test('finished guides are read back by a new controller', () async {
      await box.put(kGuidesDoneKey, [kFirstSaleGuide.id]);
      final c = container();
      expect(state(c).done, {kFirstSaleGuide.id});
      expect(state(c).running, isFalse);
    });

    test('Skip ends the guide with nothing left and nothing stored', () {
      final c = container();
      ctrl(c)
        ..start(kFirstSaleGuide)
        ..observe(cart)
        ..skip();
      expect(state(c).visible, isFalse);
      expect(state(c).done, isEmpty);
      expect(box.get(kGuidesDoneKey), isNull);
      // A later state change does nothing.
      ctrl(c).observe(receipt);
      expect(state(c).visible, isFalse);
    });

    test('the closing line can be closed', () {
      final c = container();
      ctrl(c)
        ..start(kFirstSaleGuide)
        ..observe(receipt);
      expect(state(c).outcome, isNotNull);
      ctrl(c).dismissOutcome();
      expect(state(c).visible, isFalse);
      expect(state(c).done, {kFirstSaleGuide.id});
    });
  });

  group('the first-run offer', () {
    test('pending after setup, answered for good', () async {
      final c = container();
      final store = c.read(guideStoreProvider);
      expect(store.offerPending, isFalse, reason: 'no key: an upgrade');
      await box.put(kGuideOfferKey, kGuideOfferPending);
      expect(store.offerPending, isTrue);
      await store.answerOffer();
      expect(store.offerPending, isFalse);
      expect(box.get(kGuideOfferKey), kGuideOfferAnswered);
    });

    test('finishing setup marks it pending once, never over an answer',
        () async {
      final c = container();
      final n = c.read(settingsProvider.notifier);
      await n.setOnboardingComplete(true, offerGuide: true);
      expect(box.get(kGuideOfferKey), kGuideOfferPending);
      await box.put(kGuideOfferKey, kGuideOfferAnswered);
      await n.setOnboardingComplete(true, offerGuide: true);
      expect(box.get(kGuideOfferKey), kGuideOfferAnswered);
    });

    test('completing setup any other way (the sample shop from Settings or '
        'a guide) never marks it', () async {
      final c = container();
      await c.read(settingsProvider.notifier).setOnboardingComplete(true);
      expect(box.get(kGuideOfferKey), isNull);
    });
  });

  group('sample shop only', () {
    test('a sale guide refuses to start in a real shop', () {
      final c = container(sample: false);
      expect(ctrl(c).canRun(kFirstSaleGuide), isFalse);
      expect(ctrl(c).start(kFirstSaleGuide), isFalse);
      expect(state(c).visible, isFalse);
    });

    test('leaving the sample shop mid-guide ends it', () async {
      final c = container();
      ctrl(c)
        ..start(kFirstSaleGuide)
        ..observe(cart);
      await c.read(settingsProvider.notifier).setSampleShop(null);
      expect(state(c).running, isFalse);
      expect(state(c).outcome!.text, kGuideStoppedNotSample);
      expect(state(c).done, isEmpty);
    });

    test('a state change seen in a real shop never finishes the guide', () {
      final c = container();
      ctrl(c)
        ..start(kFirstSaleGuide)
        ..observe(payment);
      // Flag gone without the listener firing yet (same tick).
      box.delete(kSampleShopKey);
      c.read(settingsProvider.notifier).reload();
      ctrl(c).observe(receipt);
      expect(state(c).done, isEmpty);
      expect(state(c).outcome!.kind, GuideOutcomeKind.stopped);
    });
  });

  group('Features switch', () {
    test('off: nothing starts', () {
      final c = container(guidesOn: false);
      expect(ctrl(c).start(kFirstSaleGuide), isFalse);
      expect(state(c).visible, isFalse);
    });

    test('switched off mid-guide: it ends at once, silently', () async {
      final c = container();
      ctrl(c)
        ..start(kFirstSaleGuide)
        ..observe(cart);
      await c.read(settingsProvider.notifier).setFeature(Feature.guides, false);
      expect(state(c).visible, isFalse);
    });

    test('defaults to on', () {
      expect(Feature.guides.defaultOn, isTrue);
      expect(FeatureFlags.defaults().isOn(Feature.guides), isTrue);
    });

    test('its line in Features names the orange dot', () {
      expect(
          Feature.guides.description,
          'Learn a task by following the orange dot through the real '
          'screens. In Help > Learn.');
    });
  });

  test('Add a product: its line in Learn', () {
    expect(kAddProductGuide.description,
        'Add a product of your own, ready to sell.');
  });

  group('missing target', () {
    testWidgets('hidden dot while missing; ends after the grace period',
        (tester) async {
      final c = container();
      ctrl(c)
        ..start(kFirstSaleGuide)
        ..observe(pos)
        ..targetVisible(false);
      expect(state(c).targetShown, isFalse);
      expect(state(c).running, isTrue);
      await tester.pump(kGuideTargetGrace - const Duration(seconds: 1));
      expect(state(c).running, isTrue);
      // Back in time: the timer is cancelled.
      ctrl(c).targetVisible(true);
      await tester.pump(const Duration(seconds: 5));
      expect(state(c).running, isTrue);
      expect(state(c).targetShown, isTrue);

      ctrl(c).targetVisible(false);
      await tester.pump(kGuideTargetGrace);
      expect(state(c).running, isFalse);
      expect(state(c).outcome!.text, kGuideStoppedMissing);
      // The closing line goes by itself.
      await tester.pump(kGuideOutcomeDuration);
      expect(state(c).visible, isFalse);
    });
  });
}
