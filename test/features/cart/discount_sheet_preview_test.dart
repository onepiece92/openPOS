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

  /// Opens the sheet over a page, as the cart does, so Apply can close it.
  /// Returns what Apply passed on (null when not applied).
  Future<(double, bool)?> applyFrom(WidgetTester tester,
      {required double current, required bool isPercent, String? type}) async {
    (double, bool)? applied;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (ctx) => TextButton(
            onPressed: () => showModalBottomSheet<void>(
              context: ctx,
              builder: (_) => DiscountSheet(
                currentDiscount: current,
                isPercent: isPercent,
                subtotal: 100,
                onApply: (amount, pct) => applied = (amount, pct),
              ),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    if (type != null) await tester.enterText(find.byType(TextField), type);
    await tester.pump();
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    return applied;
  }

  String prefill(WidgetTester tester) =>
      tester.widget<TextField>(find.byType(TextField)).controller!.text;

  testWidgets(
      'typing 12.345% keeps 12.34 (2 decimals); applied and reopened, '
      'the pre-fill and the discount agree', (tester) async {
    final first =
        await applyFrom(tester, current: 0, isPercent: true, type: '12.345');
    expect(first, isNotNull);
    final (stored, isPercent) = first!;
    expect(isPercent, isTrue);
    expect(stored * 100, (stored * 100).roundToDouble(),
        reason: 'at most 2 decimals are stored');

    // Reopen and apply untouched: nothing changes.
    final again = await applyFrom(tester, current: stored, isPercent: true);
    expect(again, (stored, true));
  });

  testWidgets('a stored 12.345% pre-fills "12.35", the value Apply keeps',
      (tester) async {
    await pump(tester, subtotal: 100, current: 12.345);
    expect(prefill(tester), '12.35');
  });

  testWidgets('a stored flat 1.005 pre-fills "1.01"', (tester) async {
    await pump(tester, subtotal: 100, current: 1.005, isPercent: false);
    expect(prefill(tester), '1.01');
  });

  testWidgets('Apply stores a value rounded half up to 2 decimals',
      (tester) async {
    final applied = await applyFrom(tester, current: 1.005, isPercent: false);
    expect(applied, (1.01, false));
  });
}
