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
import 'package:pos_app/features/guides/guides_catalog.dart';
import 'package:pos_app/features/guides/presentation/guide_launcher.dart';
import 'package:pos_app/main.dart' as app;

import 'support.dart';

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
    expect(find.byKey(kLayer), findsNothing);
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
    // The sample shop is offered Make your first sale.
    await openSampleShopDecliningOffer(t);
    step('sample shop loaded, offer declined');

    // ── Guide: Skip ─────────────────────────────────────────────────────
    await expectLearnDone(t, {});
    await startFromLearn(t, kFirstSaleGuide);
    await waitFor(t, find.byKey(kDot));
    expect(find.text(kFirstSaleStepProduct), findsOneWidget);
    await tap(t, key('guide-skip'));
    await settle(t, 1000);
    for (final k in [kLayer, kDot, kBubble, kOutcome]) {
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
    await switchOnEndOfDayIfLearnAsks(t);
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
    log('close-day: bottom view inset at the end ${keyboardInset(t)}');
    await shot('guide-close-day-done');
    await closeEndCard(t); // first: the end card goes by itself after 8 s
    final headingShown = await dayClosedHeadingOnScreen(t);
    step('guide: close day (${closeRun.taps} taps, '
        '${closeRun.hints} hint rounds)');

    await expectLearnDone(t, {
      kFirstSaleGuide.id,
      kHoldTicketGuide.id,
      kCloseDayGuide.id,
    });
    step('Learn: three guides done');
    debugPrint('TOTAL ${sw.elapsed.inSeconds}s');

    // ── KNOWN APP BUG: the one failing step, kept last ──────────────────
    // Everything above passed. See dayClosedHeadingOnScreen in support.dart.
    expect(headingShown, isTrue, reason: kDayClosedHeadingBug);
  });
}
