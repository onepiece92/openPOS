import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pos_app/app.dart' show routerProvider;
import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/features/guides/guide_controller.dart';

import '../guides/guide_app.dart';

/// Closing the day from a form scrolled down: the "Day closed" summary
/// opens at its top, heading on screen. No guide involved.
void main() {
  final app = GuideApp();
  setUp(app.setUp);

  testWidgets(
      '390x700, form scrolled down, Close day confirmed: the summary opens '
      'with "Day closed" on screen (no guide running)', (tester) async {
    await app.loadSample(tester);
    await app.settings.put(kFeaturesKey, {
      ...(app.settings.get(kFeaturesKey) as Map),
      Feature.endOfDay.name: true,
    });
    final c = await app.pump(tester, size: const Size(390, 700));
    c.read(routerProvider).go('/close-day');
    await app.settle(tester);
    await tester.tap(find.byKey(const ValueKey('open-till')));
    await app.settle(tester, 20);
    expect(c.read(guideControllerProvider).running, isFalse);

    await tester.enterText(
        find.byKey(const ValueKey('field-Counted cash')), '10');
    await app.settle(tester);
    await tester.dragUntilVisible(find.byKey(const ValueKey('close-day')),
        find.byType(Scrollable).first, const Offset(0, -150));
    await app.settle(tester);
    await tester.tap(find.byKey(const ValueKey('close-day')));
    await app.settle(tester, 20);
    await tester.tap(find.byKey(const ValueKey('confirm-close')));
    await app.settle(tester, 30);

    final heading = find.text('Day closed');
    expect(heading, findsOneWidget);
    final r = tester.getRect(heading);
    final list = tester.getRect(find.byType(Scrollable).first);
    expect(r.top, greaterThanOrEqualTo(list.top), reason: '$r in $list');
    expect(r.bottom, lessThanOrEqualTo(list.bottom), reason: '$r in $list');
    expect(heading.hitTestable(), findsOneWidget);
  });
}
