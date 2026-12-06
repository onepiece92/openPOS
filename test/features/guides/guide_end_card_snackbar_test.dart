import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pos_app/app.dart' show routerProvider;
import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/features/guides/presentation/guide_target.dart';
import 'package:pos_app/features/guides/guide_controller.dart';
import 'package:pos_app/features/guides/guides_catalog.dart';

import 'guide_app.dart';

/// The end card hides a snackbar still on screen; a guide step never does.
void main() {
  final app = GuideApp();
  setUp(app.setUp);

  const snack = 'Saved as Ticket #0002';

  void showSnack(WidgetTester tester) =>
      ScaffoldMessenger.of(tester.element(find.byType(Scaffold).first))
          .showSnackBar(const SnackBar(content: Text(snack)));

  testWidgets('a snackbar shown during a normal step is left alone',
      (tester) async {
    await app.loadSample(tester);
    final c = await app.pump(tester, size: const Size(480, 900));
    c.read(guideControllerProvider.notifier).start(kFirstSaleGuide);
    await app.settle(tester);
    expect(c.read(guideControllerProvider).guide, isNotNull);
    expect(c.read(guideControllerProvider).outcome, isNull);

    showSnack(tester);
    await app.settle(tester);
    expect(find.text(snack), findsOneWidget);
    expect(find.byKey(const ValueKey('guide-outcome')), findsNothing);
  });

  testWidgets('the end card hides the snackbar still on screen',
      (tester) async {
    await app.loadSample(tester);
    final c = await app.pump(tester, size: const Size(480, 900));
    c.read(guideControllerProvider.notifier).start(kFirstSaleGuide);
    await app.settle(tester);

    showSnack(tester);
    await app.settle(tester);
    expect(find.text(snack), findsOneWidget);

    // Ends the guide, so its end card comes up.
    await c.read(settingsProvider.notifier).setSampleShop(null);
    await app.settle(tester, 30);
    expect(find.byKey(const ValueKey('guide-outcome')), findsOneWidget);
    expect(find.text(snack), findsNothing);

    // Closes the card, so its timer is not left pending.
    c.read(guideControllerProvider.notifier).dismissOutcome();
    await app.settle(tester);
  });

  testWidgets('the real hold-ticket guide: Done card, Saved snackbar gone',
      (tester) async {
    await app.loadSample(tester);
    final c = await app.pump(tester, size: const Size(480, 900));
    c.read(routerProvider).go('/help/learn');
    await app.settle(tester);
    await tester.scrollUntilVisible(find.text(kHoldTicketTitle), 200,
        scrollable: find.byType(Scrollable).first);
    await tester.tap(find.text(kHoldTicketTitle));
    await app.settle(tester);
    for (final id in [kTargetFirstProduct, kTargetHoldTicket, kTargetHeldBar]) {
      await tester.tap(guideTarget(id).last);
      await app.settle(tester);
    }
    // The Save step's snackbar is still up under the last step.
    expect(find.textContaining('Saved as Ticket'), findsOneWidget);
    await tester.tap(guideTarget(kTargetHeldTicket).last);
    await app.settle(tester, 20);

    expect(find.text(kHoldTicketDone), findsOneWidget);
    expect(find.textContaining('Saved as Ticket'), findsNothing);
    c.read(guideControllerProvider.notifier).dismissOutcome();
    await app.settle(tester);
  });

  testWidgets('a snackbar shown after the end card is up stays visible',
      (tester) async {
    await app.loadSample(tester);
    final c = await app.pump(tester, size: const Size(480, 900));
    c.read(guideControllerProvider.notifier).start(kFirstSaleGuide);
    await app.settle(tester);
    await c.read(settingsProvider.notifier).setSampleShop(null);
    await app.settle(tester, 30);
    expect(find.byKey(const ValueKey('guide-outcome')), findsOneWidget);

    showSnack(tester);
    await app.settle(tester);
    expect(find.text(snack), findsOneWidget);
    expect(find.byKey(const ValueKey('guide-outcome')), findsOneWidget);

    c.read(guideControllerProvider.notifier).dismissOutcome();
    await app.settle(tester);
  });
}
