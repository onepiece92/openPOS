import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pos_app/app.dart' show routerProvider;
import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/features/guides/guide_controller.dart';
import 'package:pos_app/features/guides/guides_catalog.dart';
import 'package:pos_app/features/guides/presentation/guide_host.dart';
import 'package:pos_app/features/guides/presentation/guide_target.dart';

import '../features/guides/guide_app.dart';
import 'layout_support.dart';

/// The guide at 320 px wide with text at 2x: every step's line and Skip,
/// the dot, the line shown while the target is away, and the tick line,
/// all whole and on screen, with no layout error.
/// Like [withLayoutErrors], but keeps only the errors raised by the
/// guides' own widgets. The sales screen has two overflows of its own at
/// this size (the sample-shop banner and the checkout bar), not the
/// guides'.
Future<void> guideLayoutErrors(
    Future<void> Function(List<String> errors) body) async {
  final errors = <String>[];
  final previous = FlutterError.onError;
  FlutterError.onError = (details) {
    final text = details.toString();
    if (text.contains('features/guides/')) {
      errors.add(details.exceptionAsString().split('\n').first);
    }
  };
  try {
    await body(errors);
  } finally {
    FlutterError.onError = previous;
  }
}

void main() {
  final app = GuideApp();
  setUp(app.setUp);

  Finder bubble() => find.byKey(const ValueKey('guide-bubble'));
  Finder outcome() => find.byKey(const ValueKey('guide-outcome'));

  void expectWhole(WidgetTester tester, Finder f, String what) {
    expect(f, findsOneWidget, reason: what);
    expect(onScreen(tester, f), isTrue,
        reason: '$what is off screen: ${tester.getRect(f)}');
    expect(clippedText(tester, within: f), isEmpty, reason: what);
  }

  testWidgets('Make your first sale at 320 px, text 2x', (tester) async {
    await guideLayoutErrors((errors) async {
      await app.loadSample(tester);
      // Customers and Tables off here; on, in the next test.
      await app.settings.put(kFeaturesKey, {
        ...(app.settings.get(kFeaturesKey) as Map),
        Feature.customers.name: false,
        Feature.tables.name: false,
      });
      final c = await app.pump(tester, size: kSmallScreen, textScale: 2.0);
      c.read(guideControllerProvider.notifier).start(kFirstSaleGuide);
      await app.settle(tester);

      final steps = [
        kTargetFirstProduct,
        kTargetOpenCart,
        kTargetCheckout,
        kTargetConfirmCharge,
      ];
      for (final id in steps) {
        expect(c.read(guideControllerProvider).currentStep?.targets.last, id);
        expectWhole(tester, bubble(), 'line for $id');
        expect(find.text(kGuideSkip), findsOneWidget);
        expect(find.byType(GuideDot), findsOneWidget, reason: 'dot for $id');
        expect(onScreen(tester, find.text(kGuideSkip)), isTrue,
            reason: 'Skip for $id');
        expect(onScreen(tester, find.byType(GuideDot)), isTrue,
            reason: 'dot for $id');
        // The line never covers the target's middle (where a tap lands)
        // or the dot.
        final t = tester.getRect(guideTarget(id).last);
        final line = tester.getRect(bubble());
        expect(
            line.overlaps(
                Rect.fromCenter(center: t.center, width: t.width, height: 40)),
            isFalse,
            reason: 'line covers the middle of $id');
        expect(
            line.overlaps(Rect.fromCircle(
                center: tester.getCenter(find.byType(GuideDot)),
                radius: kGuideDotRadius + 2)),
            isFalse,
            reason: 'line covers the dot of $id');
        await tester.tap(guideTarget(id).last);
        await app.settle(tester, id == kTargetConfirmCharge ? 20 : 10);
      }
      expectWhole(tester, outcome(), 'done line');
      expect(find.text(kFirstSaleDone), findsOneWidget);
      await tester.pump(kGuideOutcomeDuration);
      await app.settle(tester);
      expect(errors, isEmpty);
    });
  });

  testWidgets(
      'with Customers and Tables on at 320 px, text 2x: the cart button '
      'keeps room, and the dot is on it', (tester) async {
    await guideLayoutErrors((errors) async {
      await app.loadSample(tester);
      await app.settings.put(kFeaturesKey, {
        ...(app.settings.get(kFeaturesKey) as Map),
        Feature.customers.name: true,
        Feature.tables.name: true,
      });
      final c = await app.pump(tester, size: kSmallScreen, textScale: 2.0);
      c.read(guideControllerProvider.notifier).start(kFirstSaleGuide);
      await app.settle(tester);
      await tester.tap(guideTarget(kTargetFirstProduct).last);
      await app.settle(tester);
      expect(c.read(guideControllerProvider).currentStep?.targets.last,
          kTargetOpenCart);
      expect(tester.getRect(guideTarget(kTargetOpenCart).last).width,
          greaterThanOrEqualTo(96));
      expect(find.byType(GuideDot), findsOneWidget);
      expectWhole(tester, bubble(), 'line for the cart button');
      c.read(guideControllerProvider.notifier).skip();
      await app.settle(tester);
      expect(errors, isEmpty);
    });
  });

  testWidgets('a target squeezed to nothing counts as gone, never a dot',
      (tester) async {
    await tester.pumpWidget(const Directionality(
      textDirection: TextDirection.ltr,
      child: Center(
        child: GuideTarget(id: 'squeezed', child: SizedBox.shrink()),
      ),
    ));
    final root = tester.renderObject<RenderBox>(find.byType(Directionality));
    expect(GuideTargets.isMounted('squeezed'), isTrue);
    expect(GuideTargets.look('squeezed', root: root).seen,
        GuideTargetSeen.absent);
  });

  testWidgets('the line while the target is away, and the stop line, fit',
      (tester) async {
    await guideLayoutErrors((errors) async {
      await app.loadSample(tester);
      final c = await app.pump(tester, size: kSmallScreen, textScale: 2.0);
      c.read(guideControllerProvider.notifier).start(kFirstSaleGuide);
      await app.settle(tester);
      c.read(routerProvider).go('/help/learn');
      await app.settle(tester);
      expect(find.byType(GuideDot), findsNothing);
      expectWhole(tester, bubble(), 'docked line');
      await tester.pump(kGuideTargetGrace);
      await app.settle(tester);
      expectWhole(tester, outcome(), 'stop line');
      expect(find.text(kGuideStoppedMissing), findsOneWidget);
      await tester.pump(kGuideOutcomeDuration);
      await app.settle(tester);
      expect(errors, isEmpty);
    });
  });
}
