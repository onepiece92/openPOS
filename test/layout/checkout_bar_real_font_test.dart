import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/features/guides/guides_catalog.dart';

import '../features/guides/guide_app.dart';
import 'layout_support.dart';

/// The sales screen's bottom bar with the app's own bundled font
/// (JetBrainsMono), not the test font that draws every glyph a full em
/// wide: real widths, on a common phone.
void main() {
  final app = GuideApp();

  setUpAll(() async {
    final loader = FontLoader('JetBrainsMono')
      ..addFont(rootBundle.load('assets/fonts/JetBrainsMono-Regular.ttf'))
      ..addFont(rootBundle.load('assets/fonts/JetBrainsMono-Bold.ttf'));
    await loader.load();
  });
  setUp(app.setUp);

  Future<void> cartWith(WidgetTester tester, Size size, double scale) async {
    await app.loadSample(tester);
    await app.settings.put(kFeaturesKey, {
      ...(app.settings.get(kFeaturesKey) as Map),
      Feature.heldTickets.name: true,
      Feature.customers.name: true,
      Feature.tables.name: true,
    });
    await app.pump(tester, size: size, textScale: scale);
    await tester.tap(guideTarget(kTargetFirstProduct).last);
    await app.settle(tester);
    expect(find.byKey(const ValueKey('checkout-customer')), findsOneWidget);
    expect(find.byKey(const ValueKey('checkout-table')), findsOneWidget);
  }

  Finder saveLabel() => find.descendant(
      of: find.byKey(const ValueKey('checkout-save')),
      matching: find.text('Save'));

  testWidgets(
      '360 px at 1x, Held tickets, Customers and Tables on: Save keeps its '
      'label, the cart button stays usable', (tester) async {
    await withLayoutErrors((errors) async {
      await cartWith(tester, const Size(360, 780), 1.0);
      expect(errors, isEmpty);
    });
    expect(saveLabel(), findsOneWidget);
    // 328 px inside the padding: Save 122 + 10, Customer and Table 66
    // each, leaves the cart button 64 px, as before the compact Save.
    expect(tester.getRect(guideTarget(kTargetOpenCart)).width,
        greaterThanOrEqualTo(60));
  });

  testWidgets(
      '320 px at 2x, all three on: Save is an icon, the cart button stays '
      'usable', (tester) async {
    await withLayoutErrors((errors) async {
      await cartWith(tester, kSmallScreen, 2.0);
      expect(saveLabel(), findsNothing);
      expect(tester.getRect(guideTarget(kTargetOpenCart)).width,
          greaterThanOrEqualTo(96));
      expect(errors, isEmpty);
    });
  });
}
