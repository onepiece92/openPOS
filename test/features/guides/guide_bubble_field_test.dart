import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pos_app/app.dart' show routerProvider;
import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/features/guides/guide_controller.dart';
import 'package:pos_app/features/guides/guides_catalog.dart';
import 'package:pos_app/features/guides/presentation/guide_host.dart';

import 'guide_app.dart';

/// The line next to the dot (and the docked line) never covers the text
/// field being typed into, with the keyboard up, in Close the day.
void main() {
  final app = GuideApp();
  setUp(app.setUp);

  Finder bubble() => find.byKey(const ValueKey('guide-bubble'));
  const dot = ValueKey('guide-dot');

  /// Close the day at [size] and [scale], on [step] (0: the opening cash;
  /// 1: the notes, after opening the till), with [field] focused and an
  /// [inset] px keyboard.
  Future<ProviderContainer> focusField(WidgetTester tester,
      {required Size size,
      required double inset,
      required int step,
      required String field,
      double scale = 1.0,
      bool toTarget = true}) async {
    await app.loadSample(tester);
    await app.settings.put(kFeaturesKey, {
      ...(app.settings.get(kFeaturesKey) as Map),
      Feature.endOfDay.name: true,
    });
    final c = await app.pump(tester, size: size, textScale: scale);
    c.read(routerProvider).go(kCloseDayGuide.startRoute);
    c.read(guideControllerProvider.notifier).start(kCloseDayGuide);
    await app.settle(tester);
    if (step == 1) {
      await tester.ensureVisible(guideTarget(kTargetOpenTill).last);
      await app.settle(tester);
      await tester.tap(guideTarget(kTargetOpenTill).last);
      await app.settle(tester, 20);
    }
    expect(c.read(guideControllerProvider).step, step);
    final f = find.byKey(ValueKey(field));
    // Scrolled by dragging at the left edge: at 2x text the line (docked
    // or next to the dot) covers the middle of the list, and a drag there
    // lands on the line, not the list.
    final list = find.descendant(
        of: find.byKey(const ValueKey('form')),
        matching: find.byType(Scrollable));
    final view = tester.getRect(list.first);
    final edge = Offset(6, view.center.dy);
    bool inView() =>
        f.evaluate().isNotEmpty &&
        tester.getRect(f).top >= view.top &&
        tester.getRect(f).bottom <= view.bottom;
    for (var i = 0; i < 40 && !inView(); i++) {
      await tester.dragFrom(edge, const Offset(0, -60));
      await app.settle(tester);
    }
    expect(inView(), isTrue, reason: 'scrolled to $field');
    await tester.showKeyboard(f);
    tester.view.viewInsets = FakeViewPadding(bottom: inset);
    addTearDown(tester.view.resetViewInsets);
    await app.settle(tester);
    if (!toTarget) return c;
    // The button the dot is on, at the bottom of what the keyboard leaves,
    // so the field sits just above it, as on a phone.
    final target = guideTarget(step == 0 ? kTargetOpenTill : kTargetCloseDay);
    final pos = tester.state<ScrollableState>(list.first).position;
    pos.jumpTo(pos.maxScrollExtent);
    await app.settle(tester);
    await tester.runAsync(
        () => Scrollable.ensureVisible(tester.element(target), alignment: 1));
    await app.settle(tester);
    return c;
  }

  /// The dot shown, on the step's button, above the keyboard.
  void expectDotOnTarget(WidgetTester tester, int step) {
    expect(find.byKey(dot), findsOneWidget, reason: 'the dot is shown');
    final target = tester
        .getRect(guideTarget(step == 0 ? kTargetOpenTill : kTargetCloseDay));
    final d = tester.getRect(find.byKey(dot));
    expect(d.overlaps(target), isTrue, reason: 'dot $d on $target');
  }

  void expectClear(WidgetTester tester, String field, double keyboardTop) {
    final f = tester.getRect(find.byKey(ValueKey(field)));
    expect(f.bottom, lessThanOrEqualTo(keyboardTop), reason: '$field $f');
    final line = tester.getRect(bubble());
    expect(line.overlaps(f), isFalse, reason: 'line $line over $field $f');
    expect(line.top, greaterThanOrEqualTo(0), reason: '$line');
    expect(line.bottom, lessThanOrEqualTo(keyboardTop), reason: '$line');
    final skip = tester.getRect(find.text(kGuideSkip));
    expect(skip.top, greaterThanOrEqualTo(0));
    expect(skip.bottom, lessThanOrEqualTo(keyboardTop));
  }

  Future<void> end(WidgetTester tester, ProviderContainer c) async {
    c.read(guideControllerProvider.notifier).skip();
    await app.settle(tester);
  }

  for (final (size, inset, step, field) in [
    (const Size(320, 568), 216.0, 0, 'field-Opening cash'),
    (const Size(360, 640), 280.0, 0, 'field-Opening cash'),
    (const Size(360, 640), 280.0, 1, 'notes'),
    (const Size(390, 844), 308.0, 1, 'notes'),
  ]) {
    testWidgets(
        'the line next to the dot: ${size.width.toInt()}x'
        '${size.height.toInt()}, ${inset.toInt()} px keyboard, step '
        '${step + 1}, $field focused: the dot on its target, the line off '
        'the field', (tester) async {
      final c = await focusField(tester,
          size: size, inset: inset, step: step, field: field);
      expectDotOnTarget(tester, step);
      expectClear(tester, field, size.height - inset);
      await end(tester, c);
    });
  }

  testWidgets(
      'at 2x text, the dot shown (412x915, 200 px keyboard, step 1): the '
      'line next to the dot keeps off the field', (tester) async {
    const size = Size(412, 915);
    final c = await focusField(tester,
        size: size,
        inset: 200,
        step: 0,
        field: 'field-Opening cash',
        scale: 2.0);
    expectDotOnTarget(tester, 0);
    expectClear(tester, 'field-Opening cash', size.height - 200);
    await end(tester, c);
  });

  testWidgets(
      'at 2x text, the dot not shown (390x844, 308 px keyboard, step 2, '
      'counted cash): the docked line keeps off the field', (tester) async {
    const size = Size(390, 844);
    final c = await focusField(tester,
        size: size,
        inset: 308,
        step: 1,
        field: 'field-Counted cash',
        scale: 2.0,
        toTarget: false);
    expect(find.byKey(dot), findsNothing, reason: 'the docked line');
    expectClear(tester, 'field-Counted cash', size.height - 308);
    await end(tester, c);
  });
}
