import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pos_app/app.dart' show routerProvider;
import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/features/guides/guide_controller.dart';
import 'package:pos_app/features/guides/guides_catalog.dart';
import 'package:pos_app/features/guides/presentation/guide_host.dart';

import 'guide_app.dart';

/// While a text field has focus (keyboard up), the guide's line never
/// covers it, and the line and Skip stay on screen above the keyboard.
void main() {
  final app = GuideApp();
  setUp(app.setUp);

  Finder bubble() => find.byKey(const ValueKey('guide-bubble'));

  for (final (size, inset) in [
    (const Size(390, 844), 308.0),
    (const Size(360, 640), 280.0),
  ]) {
    testWidgets(
        'Close the day, typing the counted cash at '
        '${size.width.toInt()}x${size.height.toInt()} with a '
        '${inset.toInt()} px keyboard: the line does not cover the field',
        (tester) async {
      await app.loadSample(tester);
      await app.settings.put(kFeaturesKey, {
        ...(app.settings.get(kFeaturesKey) as Map),
        Feature.endOfDay.name: true,
      });
      final c = await app.pump(tester, size: size);
      c.read(routerProvider).go(kCloseDayGuide.startRoute);
      c.read(guideControllerProvider.notifier).start(kCloseDayGuide);
      await app.settle(tester);
      await tester.tap(guideTarget(kTargetOpenTill).last);
      await app.settle(tester, 20);
      expect(c.read(guideControllerProvider).step, 1);

      final field = find.byKey(const ValueKey('field-Counted cash'));
      await tester.dragUntilVisible(
          field, find.byType(Scrollable).first, const Offset(0, -60));
      await app.settle(tester);
      await tester.tap(field);
      tester.view.viewInsets = FakeViewPadding(bottom: inset);
      addTearDown(tester.view.resetViewInsets);
      await app.settle(tester);

      final keyboardTop = size.height - inset;
      final f = tester.getRect(field);
      final line = tester.getRect(bubble());
      expect(f.bottom, lessThanOrEqualTo(keyboardTop), reason: 'field $f');
      expect(line.overlaps(f), isFalse, reason: 'line $line over field $f');
      expect(line.top, greaterThanOrEqualTo(0));
      expect(line.bottom, lessThanOrEqualTo(keyboardTop), reason: '$line');
      final skip = tester.getRect(find.text(kGuideSkip));
      expect(skip.top, greaterThanOrEqualTo(0));
      expect(skip.bottom, lessThanOrEqualTo(keyboardTop));
      expect(c.read(guideControllerProvider).running, isTrue);
      c.read(guideControllerProvider.notifier).skip();
      await app.settle(tester);
    });
  }
}
