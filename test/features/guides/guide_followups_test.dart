import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pos_app/app.dart' show routerProvider;
import 'package:pos_app/core/app_version.dart';
import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/core/whats_new/whats_new_dialog.dart'
    show whatsNewShowing;
import 'package:pos_app/features/guides/guide_controller.dart';
import 'package:pos_app/features/guides/guides_catalog.dart';
import 'package:pos_app/features/guides/presentation/guide_host.dart';
import 'package:pos_app/features/guides/presentation/guide_launcher.dart';
import 'package:pos_app/features/guides/presentation/guide_route_observer.dart';

import 'guide_app.dart';

/// Follow-ups to the guides: a search that hides every product; the top
/// route read from a route observer, not every frame.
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

  group('the top route, from a route observer', () {
    testWidgets('the app router reports to it', (tester) async {
      await app.loadSample(tester);
      final c = await app.pump(tester);
      final obs = c.read(guideRouteObserverProvider);
      expect(obs.navigator, isNotNull);
      expect(obs.pageOnTop, isTrue);
      final nav = c.read(routerProvider).routerDelegate.navigatorKey;
      final done = showDialog<void>(
          context: nav.currentContext!,
          builder: (_) => const AlertDialog(content: Text('Over it')));
      await app.settle(tester);
      expect(obs.pageOnTop, isFalse, reason: 'a dialog on top');
      nav.currentState!.pop();
      await done;
      await app.settle(tester);
      expect(obs.pageOnTop, isTrue);
      final sheet = showModalBottomSheet<void>(
          context: nav.currentContext!, builder: (_) => const Text('Sheet'));
      await app.settle(tester);
      expect(obs.pageOnTop, isFalse, reason: 'a sheet on top');
      nav.currentState!.pop();
      await sheet;
      await app.settle(tester);
      c.read(routerProvider).push('/settings').ignore();
      await app.settle(tester);
      expect(obs.pageOnTop, isTrue, reason: 'a pushed page');
      c.read(routerProvider).pop();
      await app.settle(tester);
      c.read(routerProvider).go('/orders');
      await app.settle(tester);
      expect(obs.pageOnTop, isTrue, reason: 'a replaced page');
    });
  });
}
