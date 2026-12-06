// Smoke test: drives the real app (main()) through setup and the main
// flows. Offline; uses only the Flutter SDK's own `integration_test`.
//
// Run on a COPY of the app with its own data (never the installed app):
//   1. temporarily set PRODUCT_BUNDLE_IDENTIFIER in
//      macos/Runner/Configs/AppInfo.xcconfig to com.brandbuilder.openpos.itest
//      (do not commit it), then
//   2. flutter test integration_test/smoke_test.dart -d macos
// It needs a fresh install: before each run, delete the copy's data,
//   rm -rf ~/Library/Containers/com.brandbuilder.openpos.itest/Data
//
// The run is three "installs" in one process, with the app's own Factory
// Reset between them:
//   A. a real shop: the first-run offer, the "Add a product" guide, then
//      the smoke steps (sale, hold, settings, features, nav);
//   B. a real shop set up with Guides switched off: no offer, no guides in
//      Learn;
//   C. the sample shop, on a phone-sized view: Skip, then "Make your first
//      sale", "Hold and reopen a ticket" and "Close the day" from Learn.
// The guides are followed, not scripted: [followDot] taps whatever control
// the orange dot is on until the end card shows.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:pos_app/features/guides/guide.dart';
import 'package:pos_app/features/guides/guides_catalog.dart';
import 'package:pos_app/features/guides/presentation/guide_launcher.dart';
import 'package:pos_app/features/guides/presentation/guide_target.dart';
import 'package:pos_app/features/onboarding/presentation/widgets/features_step.dart';
import 'package:pos_app/features/sample_shop/presentation/setup_choice.dart';
import 'package:pos_app/features/settings/data/factory_reset.dart';
import 'package:pos_app/main.dart' as app;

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

const _dot = ValueKey('guide-dot');
const _bubble = ValueKey('guide-bubble');
const _outcome = ValueKey('guide-outcome');
const _scrollHint = ValueKey('guide-scroll-hint');
const _layer = ValueKey('guide-layer');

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
/// line; run once, when the line first shows.
///
/// Fails when the guide stops by itself, when its overlay goes without an
/// end card, or after [maxTaps] taps / [maxRounds] rounds (it cannot loop
/// for ever).
Future<GuideRun> followDot(
  WidgetTester t, {
  required Guide guide,
  Map<String, Future<void> Function()> type = const {},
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

  bool ended() => find.byKey(_outcome).evaluate().isNotEmpty;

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
    if (run.texts.isEmpty || run.texts.last != text) {
      run.texts.add(text);
      log('${guide.id}: line "$text"');
    }
    final hint = find.byKey(_scrollHint);
    if (hint.evaluate().isNotEmpty) run.hints++;

    final typeIt = toType.remove(text);
    if (typeIt != null) {
      await typeIt();
      await settle(t, 400);
      continue;
    }

    if (find.byKey(_dot).evaluate().isEmpty) {
      if (hint.evaluate().isNotEmpty) {
        // Off screen: scroll the way the arrow points, as a user would.
        final up =
            t.widget<Icon>(hint.first).icon == Icons.arrow_upward_rounded;
        final size = t.view.physicalSize / t.view.devicePixelRatio;
        log('${guide.id}: scroll hint ${up ? 'up' : 'down'}, dragging');
        await t.dragFrom(size.center(Offset.zero), Offset(0, up ? 220 : -220));
        await settle(t, 400);
      }
      // Else the screen is changing; the guide stops itself after its grace.
      continue;
    }

    // Tap only a dot that stands still (not mid screen change).
    final at = t.getCenter(find.byKey(_dot));
    await t.pump(const Duration(milliseconds: 200));
    if (find.byKey(_dot).evaluate().isEmpty ||
        (t.getCenter(find.byKey(_dot)) - at).distance > 1) {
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
      final d = find.byKey(_dot);
      if (d.evaluate().isEmpty || (t.getCenter(d) - at).distance > 2) break;
    }
    await settle(t, 300);
  }

  if (!ended()) {
    throw TestFailure('${guide.id}: no end card after $maxRounds rounds '
        '(${run.taps} taps, lines ${run.texts})');
  }
  final outcomeText = find
      .descendant(of: find.byKey(_outcome), matching: find.byType(Text))
      .evaluate()
      .map((e) => (e.widget as Text).data)
      .toList();
  log('${guide.id}: end card $outcomeText after ${run.taps} taps, '
      '${run.hints} scroll-hint rounds');
  expect(key('guide-done-tick'), findsOneWidget,
      reason: '${guide.id} stopped instead of finishing: $outcomeText');
  expect(find.text(guide.doneText), findsOneWidget);
  expect(find.byKey(_dot), findsNothing, reason: 'no dot beside the end card');
  return run;
}

/// Closes the end card with its own button.
Future<void> closeEndCard(WidgetTester t) async {
  await tap(t, key('guide-close'));
  expect(find.byKey(_outcome), findsNothing);
  expect(find.byKey(_layer), findsNothing, reason: 'overlay gone');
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

/// Scrolls to the field labelled [label] (a drag), taps it and types.
Future<void> typeInto(WidgetTester t, String label, String text) async {
  final field = find.widgetWithText(TextField, label);
  await t.dragUntilVisible(
      field, find.byType(Scrollable).first, const Offset(0, -150));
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
  await tap(t, tile);
  await waitFor(t, find.text(kFactoryResetTitle));
  await tap(t, find.widgetWithText(FilledButton, kFactoryResetConfirmButton));
  await waitFor(t, key('setup-real'), timeout: const Duration(seconds: 90));
  await settle(t, 1000);
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  Future<void> shot(String name) async {
    try {
      await binding.takeScreenshot(name);
    } catch (_) {/* not supported on this platform */}
  }

  testWidgets('openPOS smoke', (t) async {
    final sw = Stopwatch()..start();
    void step(String s) => debugPrint('STEP $s @ ${sw.elapsed.inSeconds}s');

    app.main();
    await settle(t, 1000);

    // ── A. Onboarding (a real shop, Guides on as suggested) ─────────────
    await setUpRealShop(t);
    await shot('onboarding-confirm');
    await tap(t, find.text('Finish Setup'));
    await waitFor(t, find.text('Open POS'));
    await waitFor(t, find.text('Add product')); // empty catalogue state
    step('onboarding');
    await shot('pos-empty');

    // ── Guide 1: the first-run offer, then "Add a product" ──────────────
    // A real shop is offered Add a product (never the sample shop's sale).
    await waitFor(t, key('guide-offer-yes'));
    expect(find.text(kGuideOfferTitle), findsOneWidget);
    expect(find.text(kGuideOfferBodyRealShop), findsOneWidget);
    expect(find.text(kGuideOfferBody), findsNothing);
    await shot('guide-offer-real');
    await tap(t, key('guide-offer-yes'));
    final addRun = await followDot(t, guide: kAddProductGuide, type: {
      // The product the sale steps below sell.
      kAddProductStepSave: () async {
        await t.enterText(
            find.widgetWithText(TextFormField, 'Product name *'), 'Smoke item');
        await t.enterText(
            find.widgetWithText(TextFormField, 'Selling price *'), '1.00');
      },
    });
    expect(addRun.texts, [kAddProductStepOpen, kAddProductStepSave]);
    await shot('guide-add-product-done');
    await closeEndCard(t);
    await waitFor(t, find.text('Smoke item'));
    await expectLearnDone(t, {kAddProductGuide.id});
    step('guide: offer + add product (${addRun.taps} taps)');
    await goTo(t, '/pos');
    await waitFor(t, find.text('Smoke item'));

    // ── Theme toggle ────────────────────────────────────────────────────
    Brightness b() => Theme.of(t.element(find.byType(Scaffold).first)).brightness;
    final b0 = b();
    final toDark = b0 == Brightness.light;
    await tap(t, tooltip(toDark ? 'Switch to dark mode' : 'Switch to light mode'));
    expect(b(), toDark ? Brightness.dark : Brightness.light);
    await shot('theme-flipped');
    await tap(t, tooltip(toDark ? 'Switch to light mode' : 'Switch to dark mode'));
    expect(b(), b0);
    step('theme');

    // ── Add x2, Clear, Undo ─────────────────────────────────────────────
    await tap(t, find.text('Smoke item'));
    await tap(t, find.text('Smoke item'));
    expect(find.byIcon(Icons.shopping_cart_checkout_rounded), findsOneWidget);
    expect(find.text('2'), findsWidgets);
    await tap(t, tooltip('Clear cart'));
    await waitFor(t, find.text('Cart cleared'));
    expect(find.text('Undo'), findsOneWidget);
    expect(find.byIcon(Icons.shopping_cart_checkout_rounded), findsNothing);
    await tap(t, find.text('Undo'));
    expect(find.byIcon(Icons.shopping_cart_checkout_rounded), findsOneWidget);
    expect(find.text('2'), findsWidgets);
    step('clear+undo');

    // ── Checkout cash ───────────────────────────────────────────────────
    Future<void> payCash() async {
      if (find.textContaining('Checkout').evaluate().isEmpty) {
        await tap(t, find.byIcon(Icons.shopping_cart_checkout_rounded));
      }
      await waitFor(t, find.textContaining('Checkout'));
      await tap(t, find.textContaining('Checkout'));
      await waitFor(t, find.text('Payment'));
      await tap(t, find.text('Cash'));
      await tap(t, find.textContaining('Confirm & Charge'));
      await waitFor(t, find.text('Receipt'));
      await settle(t, 1000);
    }

    await payCash();
    await shot('receipt');
    expect(find.textContaining('Discount'), findsNothing);
    expect(find.textContaining('Walk-in'), findsNothing);
    step('cash receipt');
    await tap(t, find.text('New Sale'));
    await waitFor(t, find.text('Smoke item'));

    // ── Hold, resume from held bar, pay ─────────────────────────────────
    await tap(t, find.text('Smoke item'));
    await tap(t, find.byKey(const ValueKey('checkout-save')));
    await waitFor(t, find.text('1 held ticket'));
    expect(find.byIcon(Icons.shopping_cart_checkout_rounded), findsNothing);
    await tap(t, find.text('1 held ticket'));
    await waitFor(t, find.text('Held Tickets'));
    await shot('held-sheet');
    await tap(t, find.textContaining('1 items'));
    await waitFor(t, find.textContaining('Checkout'));
    await payCash();
    expect(find.textContaining('Discount'), findsNothing);
    await tap(t, find.text('New Sale'));
    await waitFor(t, find.text('Smoke item'));
    expect(find.text('1 held ticket'), findsNothing);
    step('hold/resume/pay');

    // ── Settings ────────────────────────────────────────────────────────
    await goTo(t, '/settings');
    await waitFor(t, find.text('Settings'));
    final autoBackups = find.text('Automatic backups');
    await t.scrollUntilVisible(autoBackups, 300,
        scrollable: find.byType(Scrollable).first);
    expect(autoBackups, findsOneWidget);
    step('settings auto backups');
    await t.scrollUntilVisible(find.text('Currency'), -300,
        scrollable: find.byType(Scrollable).first);
    await tap(t, find.text('Currency').last);
    await waitFor(t, find.text('Select Currency'));
    final handles = find.byWidgetPredicate(
        (w) => w.runtimeType.toString().contains('DragHandle'));
    expect(handles, findsNWidgets(1), reason: 'one drag handle on the sheet');
    await shot('currency-sheet');
    step('currency one handle');
    await t.tapAt(const Offset(20, 20)); // barrier
    await settle(t, 800);
    expect(find.text('Select Currency'), findsNothing);

    // ── Features ────────────────────────────────────────────────────────
    await goTo(t, '/features');
    await waitFor(t, find.text('Features').first);
    await settle(t);
    await t.scrollUntilVisible(find.text("Show what's new after updates"), 300,
        scrollable: find.byType(Scrollable).first);
    await t.scrollUntilVisible(find.text('Day/night button'), 300,
        scrollable: find.byType(Scrollable).first);
    expect(find.text('Day/night button'), findsOneWidget);
    expect(find.text("Show what's new after updates"), findsOneWidget);
    step('features');

    // ── Support > What's new ────────────────────────────────────────────
    await goTo(t, '/help/support');
    await waitFor(t, find.text('Support'));
    final wn = find.text("What's new");
    await t.scrollUntilVisible(wn, 300, scrollable: find.byType(Scrollable).first);
    await tap(t, wn);
    await waitFor(t, find.textContaining("What's new in"));
    await shot('whats-new');
    await tap(t, find.text('Got it'));
    expect(find.textContaining("What's new in"), findsNothing);
    step('whats new');

    // ── Side-nav groups collapse / expand ───────────────────────────────
    await openDrawer(t);
    await t.drag(
        find.descendant(
            of: find.byType(Drawer), matching: find.byType(Scrollable)),
        const Offset(0, 1500));
    await settle(t);
    final header = find.byKey(const ValueKey('nav-group-header-Sales'));
    final orders = find.byKey(const ValueKey('nav-/orders'));
    // Every opening starts with all groups collapsed (accordion).
    expect(orders, findsNothing, reason: 'Sales group starts collapsed');
    await tap(t, header);
    expect(orders, findsOneWidget, reason: 'Sales group expanded');
    await shot('nav-expanded');
    await tap(t, header);
    expect(orders, findsNothing, reason: 'Sales group collapsed');
    step('nav groups');

    // ── B. Guides switched off at setup: no offer, nothing in Learn ─────
    await factoryReset(t);
    step('factory reset 1');
    await setUpRealShop(t, guidesOff: true);
    await tap(t, find.text('Finish Setup'));
    await waitFor(t, find.text('Open POS'));
    await waitFor(t, find.text('Add product'));
    // The offer would be up within a frame or two of the sales screen.
    await settle(t, 4000);
    expect(key('guide-offer-yes'), findsNothing, reason: 'no offer');
    expect(find.text(kGuideOfferTitle), findsNothing);
    expect(find.byKey(_layer), findsNothing);
    await openLearn(t);
    expect(key('guides-section'), findsNothing);
    for (final g in kGuides) {
      expect(find.text(g.title), findsNothing, reason: g.id);
    }
    step('guides off: no offer, no Learn section');

    // ── C. The sample shop, phone-sized ─────────────────────────────────
    await factoryReset(t);
    step('factory reset 2');
    // A phone's width and height, so the close-day form does not fit and
    // the guide has to wait for a scroll.
    t.view.physicalSize = const Size(390, 700) * t.view.devicePixelRatio;
    addTearDown(t.view.resetPhysicalSize);
    await settle(t, 1000);
    await tap(t, key('setup-sample'));
    await tap(t, key('sample-country-US'));
    await tap(t, find.widgetWithText(FilledButton, kOpenSampleShop));
    // The sample shop is offered Make your first sale.
    await waitFor(t, key('guide-offer-yes'),
        timeout: const Duration(seconds: 90));
    expect(find.text(kGuideOfferBody), findsOneWidget);
    expect(find.text(kGuideOfferBodyRealShop), findsNothing);
    expect(key('sample-shop-banner'), findsWidgets);
    await shot('guide-offer-sample');
    await tap(t, key('guide-offer-no'));
    await settle(t, 1000);
    expect(find.byKey(_layer), findsNothing, reason: 'Not now starts nothing');
    step('sample shop loaded, offer declined');

    // ── Guide: Skip ─────────────────────────────────────────────────────
    await expectLearnDone(t, {});
    await startFromLearn(t, kFirstSaleGuide);
    await waitFor(t, find.byKey(_dot));
    expect(find.text(kFirstSaleStepProduct), findsOneWidget);
    await tap(t, key('guide-skip'));
    await settle(t, 1000);
    for (final k in [_layer, _dot, _bubble, _outcome]) {
      expect(find.byKey(k), findsNothing, reason: 'after Skip: $k');
    }
    await expectLearnDone(t, {});
    step('guide: skip leaves nothing, not done');

    // ── Guide: Make your first sale ─────────────────────────────────────
    await startFromLearn(t, kFirstSaleGuide);
    final saleRun = await followDot(t, guide: kFirstSaleGuide);
    expect(saleRun.texts, [
      kFirstSaleStepProduct,
      kFirstSaleStepCart,
      kFirstSaleStepCheckout,
      kFirstSaleStepConfirm,
    ]);
    expect(find.text('Receipt'), findsWidgets);
    await shot('guide-first-sale-done');
    await closeEndCard(t);
    await tap(t, find.text('New Sale'));
    step('guide: first sale (${saleRun.taps} taps)');

    // ── Guide: Hold and reopen a ticket ─────────────────────────────────
    await startFromLearn(t, kHoldTicketGuide);
    final holdRun = await followDot(t, guide: kHoldTicketGuide);
    expect(holdRun.texts, [
      kHoldTicketStepProduct,
      kHoldTicketStepSave,
      kHoldTicketStepResume,
    ]);
    await shot('guide-hold-ticket-done');
    await closeEndCard(t);
    // The reopened ticket is shown in the cart screen: back to the sales
    // screen (and its side menu) the way a user goes.
    await waitFor(t, find.textContaining('Checkout'));
    await tap(t, tooltip('Back'));
    step('guide: hold ticket (${holdRun.taps} taps)');

    // ── Guide: Close the day ────────────────────────────────────────────
    await openLearn(t);
    await t.scrollUntilVisible(key('guide-${kCloseDayGuide.id}'), 150,
        scrollable: find.byType(Scrollable).first);
    if (key('guide-${kCloseDayGuide.id}-needs').evaluate().isNotEmpty) {
      // End-of-day close is off here: switch it on, as Learn says.
      log('close-day: needs End-of-day close; switching it on in Features');
      await goTo(t, '/features');
      final sw = key('feature-endOfDay');
      await t.scrollUntilVisible(sw, 200,
          scrollable: find.byType(Scrollable).first);
      await tap(t, sw);
    }
    await startFromLearn(t, kCloseDayGuide);
    final closeRun = await followDot(t, guide: kCloseDayGuide, type: {
      kCloseDayStepOpen: () => typeInto(t, 'Opening cash', '20'),
      kCloseDayStepClose: () => typeInto(t, 'Counted cash', '20'),
    });
    expect(closeRun.texts.last, kCloseDayStepClose);
    // On a phone-sized view Close day is below the fold: the guide waited
    // with its arrow, and went on after the scroll (no stop).
    expect(closeRun.hints, greaterThan(0),
        reason: 'the scroll hint showed while Close day was off screen');
    final vi = t.view.viewInsets.bottom / t.view.devicePixelRatio;
    log('close-day: bottom view inset at the end $vi '
        '(software keyboard ${vi > 0 ? 'up' : 'not shown'})');
    // The closed day's summary is up (its heading may be scrolled off).
    await waitFor(t, find.text('Day closed', skipOffstage: false).evaluate().isEmpty
        ? key('done')
        : find.text('Day closed', skipOffstage: false));
    await shot('guide-close-day-done');
    await closeEndCard(t);
    step('guide: close day (${closeRun.taps} taps, '
        '${closeRun.hints} hint rounds)');

    await expectLearnDone(t, {
      kFirstSaleGuide.id,
      kHoldTicketGuide.id,
      kCloseDayGuide.id,
    });
    step('Learn: three guides done');
    debugPrint('TOTAL ${sw.elapsed.inSeconds}s');
  });
}
