// Shared by the integration tests: pumping, navigation, setup, reset, and
// following a guide's dot.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pos_app/features/guides/guide.dart';
import 'package:pos_app/features/guides/guides_catalog.dart';
import 'package:pos_app/features/guides/presentation/guide_launcher.dart';
import 'package:pos_app/features/guides/presentation/guide_target.dart';
import 'package:pos_app/features/onboarding/presentation/widgets/features_step.dart';
import 'package:pos_app/features/sample_shop/presentation/setup_choice.dart';
import 'package:pos_app/features/settings/data/factory_reset.dart';

/// Pumps in 100 ms steps until [finder] matches, or fails after [timeout].
/// (pumpAndSettle can never settle while the held-ticket bar animates.)
Future<void> waitFor(WidgetTester t, Finder finder,
    {Duration timeout = const Duration(seconds: 30)}) async {
  final end = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(end)) {
    await t.pump(const Duration(milliseconds: 100));
    if (finder.evaluate().isNotEmpty) return;
  }
  throw TestFailure('Timed out waiting for $finder');
}

/// Lets animations run for [ms] without waiting for them to settle.
Future<void> settle(WidgetTester t, [int ms = 600]) async {
  for (var i = 0; i < ms ~/ 100; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
}

Future<void> tap(WidgetTester t, Finder f) async {
  await waitFor(t, f);
  await t.tap(f.first);
  await settle(t);
}

Finder tooltip(String m) => find.byTooltip(m);

Future<void> openDrawer(WidgetTester t) async {
  final s = t.firstState<ScaffoldState>(find.byType(Scaffold).first);
  s.openDrawer();
  await settle(t, 800);
}

const _navGroupOf = {
  '/products': 'Catalogue',
  '/settings': 'Shop',
  '/features': 'Shop',
  '/help/support': 'Help',
  '/help/learn': 'Help',
};

Future<void> goTo(WidgetTester t, String route) async {
  await openDrawer(t);
  // Side-nav groups are collapsed on every opening; /pos is pinned.
  final group = _navGroupOf[route];
  if (group != null) {
    await tap(t, find.byKey(ValueKey('nav-group-header-$group')));
  }
  final tile = find.byKey(ValueKey('nav-$route'));
  await t.scrollUntilVisible(tile, 100,
      scrollable: find.descendant(
          of: find.byType(Drawer), matching: find.byType(Scrollable)));
  await tap(t, tile);
}

// ── Guides ──────────────────────────────────────────────────────────────────

const kDot = ValueKey('guide-dot');
const kBubble = ValueKey('guide-bubble');
const kOutcome = ValueKey('guide-outcome');
const kScrollHint = ValueKey('guide-scroll-hint');
const kLayer = ValueKey('guide-layer');

Finder key(String k) => find.byKey(ValueKey(k));

void log(String s) => debugPrint('GUIDE $s');

/// What [followDot] did.
class GuideRun {
  int taps = 0;

  /// Rounds in which the line showed its scroll arrow (the step's control
  /// was off screen and the guide waited).
  int hints = 0;

  /// The step lines, in the order they showed.
  final texts = <String>[];
}

/// The control the dot is on: the on-stage [GuideTarget] whose top-right
/// corner the dot sits at (the overlay nudges the dot in by at most its
/// ring to keep it on screen).
({String id, Rect rect})? dotTarget(WidgetTester t, Offset dot) {
  ({String id, Rect rect})? best;
  var bestD = double.infinity;
  for (final e in find.byType(GuideTarget).evaluate()) {
    final box = e.renderObject;
    if (box is! RenderBox || !box.attached || !box.hasSize) continue;
    final rect = box.localToGlobal(Offset.zero) & box.size;
    final d = (rect.topRight - dot).distance;
    if (d <= 27 && d < bestD) {
      bestD = d;
      best = (id: (e.widget as GuideTarget).id, rect: rect);
    }
  }
  return best;
}

/// Follows a running guide the way a user does: taps the control the dot
/// is on, scrolls (a drag) the way the line's arrow points when the
/// control is off screen, and stops at the end card. Nothing here knows a
/// guide's route.
///
/// [type]: what a user types when a step's line asks for it, by that
/// line; run once, when the line first shows. [untilLine]: return as soon
/// as that step line shows (to hand over mid-guide), without an end card.
///
/// Fails when the guide stops by itself, when its overlay goes without an
/// end card, or after [maxTaps] taps / [maxRounds] rounds (it cannot loop
/// for ever).
Future<GuideRun> followDot(
  WidgetTester t, {
  required Guide guide,
  Map<String, Future<void> Function()> type = const {},
  String? untilLine,
  int maxTaps = 10,
  int maxRounds = 150,
}) async {
  final run = GuideRun();
  final toType = {...type};
  var blank = 0;
  String? stepText() {
    final f = key('guide-text');
    return f.evaluate().isEmpty ? null : t.widget<Text>(f.first).data;
  }

  bool ended() => find.byKey(kOutcome).evaluate().isNotEmpty;

  for (var round = 0; round < maxRounds && !ended(); round++) {
    await t.pump(const Duration(milliseconds: 100));
    if (ended()) break;
    final text = stepText();
    if (text == null) {
      // Not up yet (the start) or between frames.
      if (++blank > 50) {
        throw TestFailure('${guide.id}: the overlay went without an end card');
      }
      continue;
    }
    blank = 0;
    if (text == untilLine) {
      log('${guide.id}: reached "$text" after ${run.taps} taps, '
          '${run.hints} scroll-hint rounds');
      return run;
    }
    if (run.texts.isEmpty || run.texts.last != text) {
      run.texts.add(text);
      log('${guide.id}: line "$text"');
    }
    final hint = find.byKey(kScrollHint);
    if (hint.evaluate().isNotEmpty) run.hints++;

    final typeIt = toType.remove(text);
    if (typeIt != null) {
      await typeIt();
      await settle(t, 400);
      continue;
    }

    if (find.byKey(kDot).evaluate().isEmpty) {
      if (hint.evaluate().isNotEmpty) {
        // Off screen: scroll the way the arrow points, as a user would.
        final up =
            t.widget<Icon>(hint.first).icon == Icons.arrow_upward_rounded;
        log('${guide.id}: scroll hint ${up ? 'up' : 'down'}, dragging');
        await dragListFromEdge(t, up ? 220 : -220);
        await settle(t, 400);
      }
      // Else the screen is changing; the guide stops itself after its grace.
      continue;
    }

    // Tap only a dot that stands still (not mid screen change).
    final at = t.getCenter(find.byKey(kDot));
    await t.pump(const Duration(milliseconds: 200));
    if (find.byKey(kDot).evaluate().isEmpty ||
        (t.getCenter(find.byKey(kDot)) - at).distance > 1) {
      continue;
    }
    final target = dotTarget(t, at);
    if (target == null) {
      log('${guide.id}: dot at $at is on no GuideTarget (yet)');
      continue;
    }
    if (run.taps >= maxTaps) {
      throw TestFailure('${guide.id}: $maxTaps taps and no end card; '
          'last line "$text", dot on ${target.id}');
    }
    run.taps++;
    log('${guide.id}: tap ${run.taps} on ${target.id} at '
        '${target.rect.center}');
    await t.tapAt(target.rect.center);

    // Steps move when the app's state does: wait for the dot, the line or
    // the end card to change.
    for (var i = 0; i < 50; i++) {
      await t.pump(const Duration(milliseconds: 100));
      if (ended() || stepText() != text) break;
      final d = find.byKey(kDot);
      if (d.evaluate().isEmpty || (t.getCenter(d) - at).distance > 2) break;
    }
    await settle(t, 300);
  }

  if (!ended()) {
    throw TestFailure('${guide.id}: no end card after $maxRounds rounds '
        '(${run.taps} taps, lines ${run.texts})');
  }
  final outcomeText = find
      .descendant(of: find.byKey(kOutcome), matching: find.byType(Text))
      .evaluate()
      .map((e) => (e.widget as Text).data)
      .toList();
  log('${guide.id}: end card $outcomeText after ${run.taps} taps, '
      '${run.hints} scroll-hint rounds');
  expect(key('guide-done-tick'), findsOneWidget,
      reason: '${guide.id} stopped instead of finishing: $outcomeText');
  expect(find.text(guide.doneText), findsOneWidget);
  expect(find.byKey(kDot), findsNothing, reason: 'no dot beside the end card');
  return run;
}

/// Closes the end card with its own button.
Future<void> closeEndCard(WidgetTester t) async {
  await tap(t, key('guide-close'));
  expect(find.byKey(kOutcome), findsNothing);
  expect(find.byKey(kLayer), findsNothing, reason: 'overlay gone');
}

Future<void> openLearn(WidgetTester t) async {
  await goTo(t, '/help/learn');
  await waitFor(t, find.widgetWithText(AppBar, 'Learn'));
  await settle(t);
}

/// Help > Learn lists every guide, ticked exactly for [done].
Future<void> expectLearnDone(WidgetTester t, Set<String> done) async {
  await openLearn(t);
  expect(key('guides-section'), findsOneWidget);
  for (final g in kGuides) {
    final tile = key('guide-${g.id}');
    await t.scrollUntilVisible(tile, 150,
        scrollable: find.byType(Scrollable).first);
    expect(key('guide-${g.id}-done'),
        done.contains(g.id) ? findsOneWidget : findsNothing,
        reason: '${g.id} done mark');
  }
}

Future<void> startFromLearn(WidgetTester t, Guide g) async {
  await openLearn(t);
  final tile = key('guide-${g.id}');
  await t.scrollUntilVisible(tile, 150,
      scrollable: find.byType(Scrollable).first);
  await tap(t, tile);
}

/// A user's drag up or down the screen by [dy], started near the right
/// edge of the area above the keyboard: the guide's line can sit mid-list
/// while a field has focus, and a drag started on it does not scroll.
Future<void> dragListFromEdge(WidgetTester t, double dy) async {
  final size = t.view.physicalSize / t.view.devicePixelRatio;
  final visible = size.height - keyboardInset(t);
  await t.dragFrom(Offset(size.width - 5, visible / 2), Offset(0, dy));
}

/// Drags the screen up (as [dragListFromEdge]) until [field] is built and
/// on screen.
Future<void> scrollDownTo(WidgetTester t, Finder field) async {
  for (var i = 0; i < 30 && field.hitTestable().evaluate().isEmpty; i++) {
    await dragListFromEdge(t, -150);
    await settle(t, 200);
  }
  expect(field.hitTestable(), findsOneWidget);
}

/// Scrolls to the field labelled [label] (drags), taps it and types.
Future<void> typeInto(WidgetTester t, String label, String text) async {
  final field = find.widgetWithText(TextField, label);
  await scrollDownTo(t, field);
  await settle(t, 300);
  await t.tap(field);
  await settle(t, 300);
  await t.enterText(field, text);
  await settle(t, 300);
}

// ── Setup and reset ─────────────────────────────────────────────────────────

/// "Set up my shop", through to Finish Setup. [guidesOff]: the Guides
/// switch is turned off on the suggestions step.
Future<void> setUpRealShop(WidgetTester t, {bool guidesOff = false}) async {
  await tap(t, key('setup-real')); // setup choice
  await waitFor(t, find.text('What kind of business?'));
  await tap(t, key('business-foodTruck'));
  await waitFor(t, find.text("Here's what we suggest"));
  if (guidesOff) {
    final sw = key('suggest-guides');
    await t.scrollUntilVisible(sw, 200,
        scrollable: find
            .descendant(
                of: find.byType(FeaturesStep),
                matching: find.byType(Scrollable))
            .first);
    expect(t.widget<SwitchListTile>(sw).value, isTrue,
        reason: 'Guides is suggested on');
    await tap(t, sw);
    expect(t.widget<SwitchListTile>(sw).value, isFalse);
  }
  await tap(t, find.text('Continue'));
  await waitFor(t, find.text("What's your business called?"));
  await t.enterText(find.byType(TextField).first, 'Test Shop');
  await settle(t);
  await tap(t, find.text('Continue'));
  await waitFor(t, find.text('Where are you located?'));
  await waitFor(t, find.byType(ListTile));
  await t.enterText(
      find.widgetWithText(TextField, 'Search country...'), 'United States');
  await settle(t);
  await waitFor(t, find.text('United States'));
  await tap(t, find.widgetWithText(ListTile, 'United States'));
  await tap(t, find.text('Continue'));
  // Tax step (Taxes is on for a food truck), then Confirm.
  for (var i = 0; i < 3 && find.text('Finish Setup').evaluate().isEmpty; i++) {
    await tap(t, find.text('Continue'));
  }
  await waitFor(t, find.text("You're all set!"));
}

/// Settings > Factory Reset > Erase everything (backups kept), back to the
/// setup choice like a first run.
Future<void> factoryReset(WidgetTester t) async {
  await goTo(t, '/settings');
  await waitFor(t, find.text('Settings'));
  final tile = find.text('Factory Reset');
  await t.scrollUntilVisible(tile, 300,
      scrollable: find.byType(Scrollable).first);
  // A floating SnackBar (the first-run usage disclosure shows for 12 s after
  // a fresh setup) can sit over the bottom of a phone-sized screen. Wait,
  // within [waitFor]'s limit, until the tile really receives the tap.
  await waitFor(t, tile.hitTestable());
  await tap(t, tile.hitTestable());
  await waitFor(t, find.text(kFactoryResetTitle));
  await tap(t, find.widgetWithText(FilledButton, kFactoryResetConfirmButton));
  await waitFor(t, key('setup-real'), timeout: const Duration(seconds: 90));
  await settle(t, 1000);
}


/// "Try a sample shop" (US) from the setup choice, through to the sales
/// screen with the first-run offer (the sample shop's: Make your first
/// sale) declined.
Future<void> openSampleShopDecliningOffer(WidgetTester t) async {
  await tap(t, key('setup-sample'));
  await tap(t, key('sample-country-US'));
  await tap(t, find.widgetWithText(FilledButton, kOpenSampleShop));
  await waitFor(t, key('guide-offer-yes'),
      timeout: const Duration(seconds: 90));
  expect(find.text(kGuideOfferBody), findsOneWidget);
  expect(find.text(kGuideOfferBodyRealShop), findsNothing);
  expect(key('sample-shop-banner'), findsWidgets);
  await tap(t, key('guide-offer-no'));
  await settle(t, 1000);
  expect(find.byKey(kLayer), findsNothing, reason: 'Not now starts nothing');
}

/// When Learn says "Close the day" needs End-of-day close, switches it on
/// in Features, as Learn tells the user to.
Future<void> switchOnEndOfDayIfLearnAsks(WidgetTester t) async {
  await openLearn(t);
  await t.scrollUntilVisible(key('guide-${kCloseDayGuide.id}'), 150,
      scrollable: find.byType(Scrollable).first);
  if (key('guide-${kCloseDayGuide.id}-needs').evaluate().isEmpty) return;
  log('close-day: needs End-of-day close; switching it on in Features');
  await goTo(t, '/features');
  final sw = key('feature-endOfDay');
  await t.scrollUntilVisible(sw, 200,
      scrollable: find.byType(Scrollable).first);
  await tap(t, sw);
}

/// The bottom view inset in logical pixels: the software keyboard's height
/// while it is up, else 0.
double keyboardInset(WidgetTester t) =>
    t.view.viewInsets.bottom / t.view.devicePixelRatio;

/// After a close, the closed day's summary is up with its "Day closed"
/// heading on screen, also when the form was scrolled down to "Close day".
/// Waits up to 5 s (the close writes, then reads the closed day back,
/// after the guide has already seen the day close).
Future<void> expectDayClosedHeading(WidgetTester t) async {
  final heading = find.text('Day closed');
  final end = DateTime.now().add(const Duration(seconds: 5));
  while (DateTime.now().isBefore(end) && heading.evaluate().isEmpty) {
    await t.pump(const Duration(milliseconds: 100));
  }
  if (heading.evaluate().isEmpty) {
    final any = find.text('Day closed', skipOffstage: false);
    final scroll = find.byType(Scrollable).evaluate().isEmpty
        ? null
        : t.state<ScrollableState>(find.byType(Scrollable).first).position;
    log('close-day: no "Day closed" heading on screen after 5 s; built off '
        'screen: ${any.evaluate().isNotEmpty}; list scrolled to '
        '${scroll?.pixels} of ${scroll?.maxScrollExtent}');
  }
  expect(heading.hitTestable(), findsOneWidget,
      reason: 'the closed day opens at its heading');
}
