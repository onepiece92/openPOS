// Smoke test: drives the real app (main()) through setup and the main
// flows. Offline; uses only the Flutter SDK's own `integration_test`.
//
// Run on a COPY of the app with its own data (never the installed app):
//   1. temporarily set PRODUCT_BUNDLE_IDENTIFIER in
//      macos/Runner/Configs/AppInfo.xcconfig to com.brandbuilder.openpos.itest
//      (do not commit it), then
//   2. flutter test integration_test/smoke_test.dart -d macos
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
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

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  Future<void> shot(String name) async {
    try {
      await binding.takeScreenshot(name);
    } catch (_) {/* not supported on this platform */}
  }

  testWidgets('openPOS smoke', (t) async {
    final sw = Stopwatch()..start();
    void step(String s) => debugPrint('STEP ${s} @ ${sw.elapsed.inSeconds}s');

    app.main();
    await settle(t, 1000);

    // ── Onboarding ──────────────────────────────────────────────────────
    await tap(t, find.byKey(const ValueKey('setup-real'))); // setup choice
    await waitFor(t, find.text('What kind of business?'));
    await tap(t, find.byKey(const ValueKey('business-foodTruck')));
    await waitFor(t, find.text("Here's what we suggest"));
    await tap(t, find.text('Continue'));
    await waitFor(t, find.text("What's your business called?"));
    await t.enterText(find.byType(TextField).first, 'Test Shop');
    await settle(t);
    await tap(t, find.text('Continue'));
    await waitFor(t, find.text('Where are you located?'));
    await waitFor(t, find.byType(ListTile));
    await t.enterText(find.widgetWithText(TextField, 'Search country...'), 'United States');
    await settle(t);
    await waitFor(t, find.text('United States'));
    await tap(t, find.widgetWithText(ListTile, 'United States'));
    await tap(t, find.text('Continue'));
    // Tax step (Taxes is on for a food truck), then Confirm.
    for (var i = 0; i < 3 && find.text('Finish Setup').evaluate().isEmpty; i++) {
      await tap(t, find.text('Continue'));
    }
    await waitFor(t, find.text("You're all set!"));
    await shot('onboarding-confirm');
    await tap(t, find.text('Finish Setup'));
    await waitFor(t, find.text('Open POS'));
    await waitFor(t, find.text('Add product')); // empty catalogue state
    step('onboarding');
    await shot('pos-empty');

    // ── Add product ─────────────────────────────────────────────────────
    await goTo(t, '/products');
    await tap(t, find.text('Add product'));
    await waitFor(t, find.text('New Product'));
    await t.enterText(find.widgetWithText(TextFormField, 'Product name *'), 'Smoke item');
    await t.enterText(find.widgetWithText(TextFormField, 'Selling price *'), '1.00');
    await settle(t);
    await tap(t, find.widgetWithText(FilledButton, 'Add Product'));
    await waitFor(t, find.text('Smoke item'));
    step('add product');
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
    debugPrint('TOTAL ${sw.elapsed.inSeconds}s');
  });
}
