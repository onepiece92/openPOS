// "Close the day" with the real software keyboard: the guide's dot and
// line while "Counted cash" is focused, and the guide finishing after the
// scroll to "Close day". Offline; drives the real app (main()).
//
// Run on a COPY of the app with its own data, on a fresh install of it
// (bundle id com.brandbuilder.openpos.itest, set temporarily, never
// committed), debug build:
//   iOS simulator, software keyboard on (hardware keyboard disconnected):
//     flutter test integration_test/close_day_keyboard_test.dart -d <simulator id>
//   macOS (no software keyboard: the inset stays 0 and is only logged):
//     flutter test integration_test/close_day_keyboard_test.dart -d macos
//
// It prints "SHOT <name>" and then holds still for 4 s, so a script
// watching the output can take a screenshot from outside
// (xcrun simctl io <device> screenshot).
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:pos_app/features/guides/guides_catalog.dart';
import 'package:pos_app/main.dart' as app;

import 'support.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Close the day guide under the software keyboard', (t) async {
    final mobile = defaultTargetPlatform == TargetPlatform.iOS ||
        defaultTargetPlatform == TargetPlatform.android;

    Future<void> hold(String name) async {
      debugPrint('SHOT $name');
      await settle(t, 4000);
    }

    Size screen() => t.view.physicalSize / t.view.devicePixelRatio;

    /// Where the guide's overlay is against the top of the keyboard.
    void report(String when) {
      final inset = keyboardInset(t);
      final top = screen().height - inset;
      Rect? rect(Key k) =>
          find.byKey(k).evaluate().isEmpty ? null : t.getRect(find.byKey(k));
      final dot = rect(kDot);
      final bubble = rect(kBubble);
      log('kbd [$when]: screen ${screen()}, inset $inset, keyboard top $top; '
          'dot ${dot ?? 'none'}; line ${bubble ?? 'none'}; '
          'scroll hint ${find.byKey(kScrollHint).evaluate().isNotEmpty}; '
          'end card ${find.byKey(kOutcome).evaluate().isNotEmpty}');
    }

    app.main();
    await settle(t, 1000);
    if (!mobile) {
      // A phone's size on the desktop, so the form does not fit.
      t.view.physicalSize = const Size(390, 700) * t.view.devicePixelRatio;
      addTearDown(t.view.resetPhysicalSize);
      await settle(t, 1000);
    }
    await openSampleShopDecliningOffer(t);
    await switchOnEndOfDayIfLearnAsks(t);
    await startFromLearn(t, kCloseDayGuide);

    // Step 1: Open (the opening cash is already suggested).
    await waitFor(t, find.text(kCloseDayStepOpen));
    await waitFor(t, find.byKey(kDot));
    await settle(t, 600);
    final open = dotTarget(t, t.getCenter(find.byKey(kDot)));
    expect(open?.id, kTargetOpenTill);
    await t.tapAt(open!.rect.center);
    await waitFor(t, find.text(kCloseDayStepClose));
    await settle(t, 1000);
    report('day open, nothing focused');

    // Step 2: scroll to Counted cash and tap it: the keyboard comes up.
    final counted = find.widgetWithText(TextField, 'Counted cash');
    await t.dragUntilVisible(
        counted, find.byType(Scrollable).first, const Offset(0, -150));
    await settle(t, 400);
    await t.tap(counted);
    for (var i = 0; i < 50 && keyboardInset(t) == 0; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    await settle(t, 1000);
    final inset = keyboardInset(t);
    report('Counted cash focused');
    if (mobile) {
      expect(inset, greaterThan(0),
          reason: 'the software keyboard is up (is a hardware keyboard '
              'connected to the simulator?)');
    }
    await hold('1-field-focused');

    // Past the 6 s after which a guide whose control is gone stops: under
    // the keyboard it is waited for instead.
    await settle(t, 4000);
    report('8 s after focus');
    expect(find.byKey(kOutcome), findsNothing,
        reason: 'the guide waits under the keyboard, it does not stop');
    expect(find.byKey(kBubble), findsOneWidget, reason: 'its line is up');
    final hintWhileFocused = find.byKey(kScrollHint).evaluate().isNotEmpty;
    final dotWhileFocused = find.byKey(kDot).evaluate().isNotEmpty;
    // Dot and line stay above the keyboard.
    final kbdTop = screen().height - keyboardInset(t);
    expect(t.getRect(find.byKey(kBubble)).bottom, lessThanOrEqualTo(kbdTop),
        reason: 'the line is above the keyboard');
    if (dotWhileFocused) {
      expect(t.getRect(find.byKey(kDot)).bottom, lessThanOrEqualTo(kbdTop),
          reason: 'the dot is above the keyboard');
    }
    // The field being typed into against the guide's line.
    final fieldRect = t.getRect(counted);
    final lineRect = t.getRect(find.byKey(kBubble));
    final lineOverField = fieldRect.overlaps(lineRect);
    log('kbd: Counted cash field $fieldRect; line $lineRect; the line '
        '${lineOverField ? 'COVERS' : 'is clear of'} the focused field');
    await hold('2-after-8s');

    await t.enterText(counted, '20');
    await settle(t, 600);
    report('20 typed');

    // The rest by the dot: scroll the way the arrow points to Close day,
    // tap it, confirm.
    final run = await followDot(t, guide: kCloseDayGuide);
    report('end card');
    log('kbd: summary: inset while focused $inset; while focused the dot was '
        '${dotWhileFocused ? 'shown' : 'hidden'} and the scroll hint '
        '${hintWhileFocused ? 'shown' : 'not shown'}; then ${run.taps} taps, '
        '${run.hints} scroll-hint rounds to the end card');
    await hold('3-end-card');
    await closeEndCard(t); // first: the end card goes by itself after 8 s
    final headingShown = await dayClosedHeadingOnScreen(t);
    debugPrint('KEYBOARD PART DONE');

    // ── KNOWN APP BUG: the one failing step, kept last ──────────────────
    // Everything above passed. See dayClosedHeadingOnScreen in support.dart.
    expect(headingShown, isTrue, reason: kDayClosedHeadingBug);
    // KNOWN APP BUG (second, also not fixed here): with the keyboard up
    // the focused field sits just above the keyboard, and so does the
    // guide's docked line, on top of it: the user cannot see what they
    // type into Counted cash.
    expect(lineOverField, isFalse,
        reason: 'KNOWN APP BUG: the guide line covers the focused Counted '
            'cash field while the keyboard is up');
  });
}
