import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pos_app/core/app_version.dart';
import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/core/whats_new/whats_new_dialog.dart'
    show whatsNewShowing;
import 'package:pos_app/features/guides/guide_controller.dart';
import 'package:pos_app/features/guides/guides_catalog.dart';
import 'package:pos_app/features/guides/presentation/guide_host.dart';
import 'package:pos_app/features/guides/presentation/guide_launcher.dart';

import 'guide_app.dart';

/// Follow-ups to the guides: a search that hides every product.
void main() {
  final app = GuideApp();
  setUp(() async {
    await app.setUp();
    guideOfferShowing.value = false;
    whatsNewShowing.value = false;
    await app.settings.put(kWhatsNewSeenKey, kAppVersion);
  });

  const dot = ValueKey('guide-dot');

  testWidgets(
      'a search that hides every product: no scroll arrow; the dot is on '
      'Clear with a line that says so, and clearing brings the step back',
      (tester) async {
    await app.loadSample(tester);
    final c = await app.pump(tester);
    c.read(guideControllerProvider.notifier).start(kFirstSaleGuide);
    await app.settle(tester);
    await tester.enterText(
        find.widgetWithText(TextField, 'Search products...'), 'zzzzqq');
    await app.settle(tester);
    expect(guideTarget(kTargetFirstProduct), findsNothing);

    expect(find.byKey(const ValueKey('guide-scroll-hint')), findsNothing);
    expect(find.text(kGuideClearFilterLine), findsOneWidget);
    expect(find.text(kFirstSaleStepProduct), findsNothing);
    final clear = tester.getRect(guideTarget(kTargetClearFilter));
    expect((tester.getCenter(find.byKey(dot)) - clear.topRight).distance,
        lessThanOrEqualTo(kGuideRingRadius));
    await tester.pump(kGuideTargetGrace + const Duration(seconds: 1));
    await app.settle(tester);
    expect(c.read(guideControllerProvider).running, isTrue);

    await tester.tap(guideTarget(kTargetClearFilter));
    await app.settle(tester);
    expect(find.text(kFirstSaleStepProduct), findsOneWidget);
    final first = tester.getRect(guideTarget(kTargetFirstProduct).last);
    expect((tester.getCenter(find.byKey(dot)) - first.topRight).distance,
        lessThanOrEqualTo(kGuideRingRadius));
    c.read(guideControllerProvider.notifier).skip();
    await app.settle(tester);
  });
}
