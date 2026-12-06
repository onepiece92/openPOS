import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/features/guides/guide_controller.dart';
import 'package:pos_app/features/guides/guides_catalog.dart';

import 'guide_app.dart';

/// The end card closes on a tap anywhere on it, on its Close button, or
/// by itself after [kGuideOutcomeDuration].
void main() {
  final app = GuideApp();
  setUp(app.setUp);

  const card = ValueKey('guide-outcome');

  /// A guide stopped by leaving the sample shop: its end card is up.
  Future<ProviderContainer> endCard(WidgetTester tester) async {
    await app.loadSample(tester);
    final c = await app.pump(tester, size: const Size(480, 900));
    c.read(guideControllerProvider.notifier).start(kFirstSaleGuide);
    await app.settle(tester);
    await c.read(settingsProvider.notifier).setSampleShop(null);
    await app.settle(tester);
    expect(
        c.read(guideControllerProvider).outcome?.text, kGuideStoppedNotSample);
    expect(find.byKey(card), findsOneWidget);
    return c;
  }

  testWidgets('a tap on the end card\'s text closes it', (tester) async {
    final c = await endCard(tester);
    await tester.tap(find.text(kGuideStoppedNotSample));
    await app.settle(tester);
    expect(find.byKey(card), findsNothing);
    expect(c.read(guideControllerProvider).outcome, isNull);
  });

  testWidgets('a tap on the end card\'s empty corner closes it',
      (tester) async {
    final c = await endCard(tester);
    await tester
        .tapAt(tester.getBottomLeft(find.byKey(card)) + const Offset(6, -6));
    await app.settle(tester);
    expect(find.byKey(card), findsNothing);
    expect(c.read(guideControllerProvider).outcome, isNull);
  });

  testWidgets('the Close button still closes it', (tester) async {
    await endCard(tester);
    await tester.tap(find.byKey(const ValueKey('guide-close')));
    await app.settle(tester);
    expect(find.byKey(card), findsNothing);
  });

  testWidgets('left alone, it closes after 8 s', (tester) async {
    await endCard(tester);
    await tester.pump(kGuideOutcomeDuration - const Duration(seconds: 2));
    expect(find.byKey(card), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    await app.settle(tester);
    expect(find.byKey(card), findsNothing);
  });
}
