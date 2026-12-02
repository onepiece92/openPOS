import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pos_app/features/cart/presentation/widgets/discount_sheet.dart';

/// The discount sheet previews exactly what the cart applies (rounded to the
/// cent, clamped to the subtotal), and reopening it keeps the stored percent.
void main() {
  Future<void> pump(WidgetTester tester,
      {required double subtotal,
      double current = 0,
      bool isPercent = true}) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: DiscountSheet(
          currentDiscount: current,
          isPercent: isPercent,
          subtotal: subtotal,
          onApply: (_, __) {},
        ),
      ),
    ));
  }

  Future<void> typePercent(WidgetTester tester, String pct) async {
    await tester.tap(find.text('Percentage (%)'));
    await tester.pump();
    await tester.enterText(find.byType(TextField), pct);
    await tester.pump();
  }

  testWidgets('15% on 0.10 previews −0.02, as the cart applies',
      (tester) async {
    await pump(tester, subtotal: 0.10, isPercent: false);
    await typePercent(tester, '15');
    expect(find.text('− 0.02'), findsOneWidget);
  });

  testWidgets('150% on 10.00 previews −10.00 (clamped to the subtotal)',
      (tester) async {
    await pump(tester, subtotal: 10.00, isPercent: false);
    await typePercent(tester, '150');
    expect(find.text('− 10.00'), findsOneWidget);
  });

  testWidgets('reopening a 12.25% discount pre-fills "12.25"', (tester) async {
    await pump(tester, subtotal: 100, current: 12.25);
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.controller!.text, '12.25');
  });

  testWidgets('a whole percent pre-fills without trailing zeros',
      (tester) async {
    await pump(tester, subtotal: 100, current: 10);
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.controller!.text, '10');
  });
}
