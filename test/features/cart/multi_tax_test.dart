// Several taxes on one sale, and per-product rates: the worked examples of
// the multi-tax spec (notes/multi-tax-rules-2026-11-27.md), each to the cent.
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:pos_app/core/database/app_database.dart' show TaxRate;
import 'package:pos_app/core/utils/money.dart';
import 'package:pos_app/features/cart/domain/cart_calculator.dart';
import 'package:pos_app/features/cart/domain/cart_item.dart';
import 'package:pos_app/features/cart/domain/cart_session.dart';
import 'package:pos_app/features/cart/domain/cart_summary.dart';

CartSession sess({double discount = 0, bool pct = false, bool tax = true}) =>
    CartSession(
      ticketNumber: '#1',
      openedAt: DateTime(2026, 1, 1),
      orderDiscount: discount,
      orderDiscountIsPercent: pct,
      taxEnabled: tax,
    );

CartItem it(int id, double price, {int qty = 1, bool taxable = true}) =>
    CartItem(
        productId: id,
        name: 'p$id',
        unitPrice: price,
        quantity: qty,
        isTaxable: taxable);

TaxRate rate(int id, String name, double r,
        {bool inclusive = false,
        bool compound = false,
        String mode = 'half_up'}) =>
    TaxRate(
      id: id,
      name: name,
      rate: r,
      inclusionType: inclusive ? 'inclusive' : 'exclusive',
      roundingMode: mode,
      isCompound: compound,
      isActive: true,
      createdAt: DateTime(2026, 1, 1),
      updatedAt: DateTime(2026, 1, 1),
    );

/// The two identities every summary must hold: Σ rows = tax, and
/// subtotal − discount + tax − inclusive tax − loyalty = total.
void reconciles(CartSummary s) {
  int c(double v) => (v * 100).round();
  final rows = s.taxLines.fold<int>(0, (a, l) => a + c(l.amount));
  final incl =
      s.taxLines.where((l) => l.isInclusive).fold<int>(0, (a, l) => a + c(l.amount));
  expect(rows, c(s.taxAmount), reason: 'tax rows add up to the tax');
  expect(c(s.subtotal) - c(s.orderDiscount) + c(s.taxAmount) - incl -
          c(s.loyaltyDiscount),
      c(s.total),
      reason: 'the total reconciles');
  expect(s.lineTaxes.fold<int>(0, (a, v) => a + c(v)), c(s.taxAmount),
      reason: 'line shares add up to the tax');
}

TaxLine row(CartSummary s, String name) =>
    s.taxLines.firstWhere((l) => l.name == name);

void main() {
  final cgst = rate(1, 'CGST', 0.09);
  final sgst = rate(2, 'SGST', 0.09);

  test('Ex. 1: India CGST 9 % + SGST 9 % exclusive', () {
    final s = CartCalculator.compute(
        items: [it(1, 1234.50)], session: sess(), selectedRates: [cgst, sgst]);
    expect(row(s, 'CGST').amount, 111.11);
    expect(row(s, 'SGST').amount, 111.11);
    expect(row(s, 'CGST').taxableAmount, 1234.50);
    expect(s.taxAmount, 222.22);
    expect(s.total, 1456.72);
    reconciles(s);
  });

  test('Ex. 1b: the same rates inclusive back out together (7.63 + 7.63)',
      () {
    final s = CartCalculator.compute(items: [
      it(1, 100)
    ], session: sess(), selectedRates: [
      rate(1, 'CGST', 0.09, inclusive: true),
      rate(2, 'SGST', 0.09, inclusive: true),
    ]);
    expect(row(s, 'CGST').amount, 7.63);
    expect(row(s, 'SGST').amount, 7.63);
    expect(s.taxAmount, 15.26);
    expect(row(s, 'CGST').taxableAmount, 84.74);
    expect(s.total, 100.00);
    reconciles(s);
  });

  final sc = rate(1, 'Service', 0.10);
  final vatOnTop = rate(2, 'VAT', 0.13, compound: true);

  test('Ex. 2: Nepal service 10 % + VAT 13 % on top, exclusive', () {
    final s = CartCalculator.compute(
        items: [it(1, 1234.56)], session: sess(), selectedRates: [vatOnTop, sc]);
    expect(s.taxLines.map((l) => l.name), ['Service', 'VAT'],
        reason: 'side by side first, then on top');
    expect(row(s, 'Service').amount, 123.46);
    expect(row(s, 'VAT').taxableAmount, 1358.02);
    expect(row(s, 'VAT').amount, 176.54);
    expect(row(s, 'VAT').isCompound, isTrue);
    expect(s.taxAmount, 300.00);
    expect(s.total, 1534.56);
    reconciles(s);
  });

  test('Ex. 2b: with a 10 % order discount first', () {
    final s = CartCalculator.compute(
        items: [it(1, 1234.56)],
        session: sess(discount: 10, pct: true),
        selectedRates: [sc, vatOnTop]);
    expect(s.orderDiscount, 123.46);
    expect(row(s, 'Service').taxableAmount, 1111.10);
    expect(row(s, 'Service').amount, 111.11);
    expect(row(s, 'VAT').taxableAmount, 1222.21);
    expect(row(s, 'VAT').amount, 158.89);
    expect(s.total, 1381.10);
    reconciles(s);
  });

  test('Ex. 2c: both inclusive, price 1,500.00', () {
    final s = CartCalculator.compute(items: [
      it(1, 1500)
    ], session: sess(), selectedRates: [
      rate(1, 'Service', 0.10, inclusive: true),
      rate(2, 'VAT', 0.13, inclusive: true, compound: true),
    ]);
    expect(row(s, 'Service').amount, 120.68);
    expect(row(s, 'VAT').amount, 172.57);
    expect(row(s, 'Service').taxableAmount, 1206.75);
    expect(row(s, 'VAT').taxableAmount, 1327.43);
    expect(s.total, 1500.00);
    reconciles(s);
  });

  test('Ex. 3: VAT 13 % inclusive + service 10 % exclusive', () {
    final s = CartCalculator.compute(items: [
      it(1, 250)
    ], session: sess(), selectedRates: [
      rate(1, 'VAT', 0.13, inclusive: true),
      rate(2, 'Service', 0.10),
    ]);
    expect(row(s, 'VAT').amount, 28.76);
    expect(row(s, 'Service').taxableAmount, 221.24);
    expect(row(s, 'Service').amount, 22.12);
    expect(s.taxAmount, 50.88);
    expect(s.total, 272.12);
    reconciles(s);
  });

  test('Ex. 4: an exempt item stays out; 10 % order discount', () {
    final s = CartCalculator.compute(
        items: [it(1, 500, taxable: false), it(2, 200)],
        session: sess(discount: 10, pct: true),
        selectedRates: [cgst, sgst]);
    expect(s.orderDiscount, 70);
    expect(row(s, 'CGST').taxableAmount, 180);
    expect(row(s, 'CGST').amount, 16.20);
    expect(row(s, 'SGST').amount, 16.20);
    expect(s.taxAmount, 32.40);
    expect(s.total, 662.40);
    expect(s.lineTaxes, [0.0, 32.40]);
    reconciles(s);
  });

  test('Ex. 5: 3 × 0.50 at GST 2.5 % + 2.5 % rounds once per rate', () {
    final s = CartCalculator.compute(
        items: [it(1, 0.5), it(2, 0.5), it(3, 0.5)],
        session: sess(),
        selectedRates: [rate(1, 'CGST', 0.025), rate(2, 'SGST', 0.025)]);
    expect(row(s, 'CGST').amount, 0.04);
    expect(row(s, 'SGST').amount, 0.04);
    expect(s.taxAmount, 0.08);
    expect(s.total, 1.58);
    expect(s.lineTaxes, [0.03, 0.03, 0.02]);
    reconciles(s);
  });

  test('an inclusive compound rate next to an exclusive one is ignored', () {
    final s = CartCalculator.compute(items: [
      it(1, 100)
    ], session: sess(), selectedRates: [
      rate(1, 'Service', 0.10),
      rate(2, 'VAT', 0.13, inclusive: true, compound: true),
    ]);
    expect(s.taxLines.map((l) => l.name), ['Service']);
    expect(s.total, 110);
    expect(s.taxNotices, ["Not charged: VAT can't go with Service"],
        reason: 'never dropped silently');
    reconciles(s);
  });

  test('a product\'s own invalid mix is reported too; valid carts say nothing',
      () {
    final s = CartCalculator.compute(
      items: [it(1, 100), it(2, 100)],
      session: sess(),
      selectedRates: [cgst],
      productRates: {
        2: [
          rate(3, 'Service', 0.10),
          rate(4, 'VAT', 0.13, inclusive: true, compound: true),
        ]
      },
    );
    expect(s.taxNotices, ["Not charged: VAT can't go with Service"]);
    expect(
        CartCalculator.compute(
                items: [it(1, 100)], session: sess(), selectedRates: [cgst, sgst])
            .taxNotices,
        isEmpty);
  });

  test('a compound rate with no side-by-side rate acts side by side', () {
    final s = CartCalculator.compute(
        items: [it(1, 100)], session: sess(), selectedRates: [vatOnTop]);
    expect(s.taxAmount, 13);
    expect(row(s, 'VAT').taxableAmount, 100);
  });

  test('the same rate twice counts once', () {
    final s = CartCalculator.compute(
        items: [it(1, 100)], session: sess(), selectedRates: [cgst, cgst]);
    expect(s.taxLines, hasLength(1));
    expect(s.taxAmount, 9);
  });

  group('per-product rates', () {
    final food = rate(1, 'MwSt', 0.07, inclusive: true);
    final drinks = rate(2, 'MwSt', 0.19, inclusive: true);

    test('Germany: 7 % food + 19 % drinks, prices with tax', () {
      // Bread 3.50 + cake 2.40 at 7 %, cola 2.90 × 2 at 19 % (store default).
      final s = CartCalculator.compute(
        items: [it(1, 3.50), it(2, 2.40), it(3, 2.90, qty: 2)],
        session: sess(),
        selectedRates: [drinks],
        productRates: {
          1: [food],
          2: [food],
        },
      );
      // 7 %: 5.90 × 0.07 / 1.07 = 0.38598 → 0.39; base 5.51.
      // 19 %: 5.80 × 0.19 / 1.19 = 0.92605 → 0.93; base 4.87.
      expect(s.taxLines.map((l) => (l.taxRateId, l.amount, l.taxableAmount)),
          [(1, 0.39, 5.51), (2, 0.93, 4.87)]);
      expect(s.taxAmount, 1.32);
      expect(s.total, 11.70);
      // Each line carries its own rate's tax.
      expect(s.lineTaxes, [0.23, 0.16, 0.93]);
      reconciles(s);
    });

    test('a 10 % order discount comes off each rate pro rata', () {
      final s = CartCalculator.compute(
        items: [it(1, 100), it(2, 100)],
        session: sess(discount: 10, pct: true),
        selectedRates: [rate(2, 'MwSt', 0.19)],
        productRates: {
          1: [rate(1, 'MwSt', 0.07)]
        },
      );
      expect(s.taxLines.map((l) => (l.amount, l.taxableAmount)),
          [(6.30, 90.0), (17.10, 90.0)]);
      expect(s.total, 180 + 6.30 + 17.10);
      reconciles(s);
    });

    test('exempt still wins over a product\'s own rates', () {
      final s = CartCalculator.compute(
        items: [it(1, 100, taxable: false)],
        session: sess(),
        selectedRates: const [],
        productRates: {
          1: [food]
        },
      );
      expect(s.taxLines, isEmpty);
      expect(s.taxAmount, 0);
    });

    test('the cart\'s rates do not touch lines with their own', () {
      final s = CartCalculator.compute(
        items: [it(1, 100), it(2, 100)],
        session: sess(),
        selectedRates: [cgst, sgst],
        productRates: {
          1: [rate(3, 'IGST', 0.05)]
        },
      );
      expect(s.taxLines.map((l) => (l.name, l.amount, l.taxableAmount)), [
        ('CGST', 9.0, 100.0),
        ('SGST', 9.0, 100.0),
        ('IGST', 5.0, 100.0),
      ]);
      expect(s.lineTaxes, [5.0, 18.0]);
      reconciles(s);
    });

    test('a product\'s rate used nowhere in the cart is not shown', () {
      final s = CartCalculator.compute(
        items: [it(2, 100)],
        session: sess(),
        selectedRates: [cgst],
        productRates: {
          1: [rate(3, 'IGST', 0.05)]
        },
      );
      expect(s.taxLines.map((l) => l.name), ['CGST']);
    });

    test('one rate on several groups is rounded once for the invoice', () {
      // CGST on both groups: 0.50 + 0.50 at 9 % = 0.09 (0.045 + 0.045),
      // not 0.05 + 0.05.
      final s = CartCalculator.compute(
        items: [it(1, 0.5), it(2, 0.5)],
        session: sess(),
        selectedRates: [cgst],
        productRates: {
          1: [cgst, rate(3, 'Cess', 0.01)]
        },
      );
      expect(row(s, 'CGST').amount, 0.09);
      expect(row(s, 'CGST').taxableAmount, 1.0);
      reconciles(s);
    });

    test('a product whose own rates equal the cart\'s changes nothing', () {
      final plain = CartCalculator.compute(
          items: [it(1, 0.33), it(2, 0.33), it(3, 0.34)],
          session: sess(),
          selectedRates: [cgst, sgst]);
      final own = CartCalculator.compute(
          items: [it(1, 0.33), it(2, 0.33), it(3, 0.34)],
          session: sess(),
          selectedRates: [cgst, sgst],
          productRates: {
            2: [sgst, cgst]
          });
      expect(own.taxAmount, plain.taxAmount);
      expect(own.lineTaxes, plain.lineTaxes);
    });
  });

  group('a shop without product rates sees no change', () {
    // Random single-rate carts (the only kind 1.2.0 could make) against a
    // frozen copy of the 1.2.0 engine.
    test('totals, tax and line shares match the 1.2.0 engine', () {
      final rnd = Random(7);
      var compared = 0;
      for (var k = 0; k < 3000; k++) {
        final items = [
          for (var i = 0; i < 1 + rnd.nextInt(6); i++)
            it(i, rnd.nextInt(200000) / 100,
                qty: 1 + rnd.nextInt(9), taxable: rnd.nextInt(5) != 0),
        ];
        final rates = rnd.nextInt(5) == 0
            ? <TaxRate>[]
            : [
                rate(1, 'T', [0.13, 0.05, 0.0825, 0.18, 0.2][rnd.nextInt(5)],
                    inclusive: rnd.nextBool(),
                    compound: rnd.nextInt(4) == 0,
                    mode: ['half_up', 'half_even', 'truncate'][rnd.nextInt(3)])
              ];
        final session = sess(
            discount: rnd.nextBool() ? rnd.nextInt(30).toDouble() : 0,
            pct: rnd.nextBool(),
            tax: rnd.nextInt(8) != 0);
        final now = CartCalculator.compute(
            items: items, session: session, selectedRates: rates);
        final old = _legacy(items, session, rates);
        expect(now.subtotal, old.subtotal);
        expect(now.orderDiscount, old.discount);
        expect(now.taxAmount, old.tax);
        expect(now.total, old.total);
        expect(now.lineTaxes, old.lineTaxes);
        expect([for (final l in now.taxLines) (l.amount, l.taxableAmount)],
            old.rows);
        compared++;
      }
      expect(compared, 3000);
    });
  });
}

/// The 1.2.0 cart tax maths, frozen (one rate at most, isCompound unread).
({
  double subtotal,
  double discount,
  double tax,
  double total,
  List<double> lineTaxes,
  List<(double, double)> rows,
}) _legacy(List<CartItem> items, CartSession session, List<TaxRate> rates) {
  var subtotal = 0.0;
  for (final i in items) {
    subtotal += i.lineSubtotal;
  }
  subtotal = roundMoney(subtotal);
  final raw = session.orderDiscountIsPercent
      ? subtotal * (session.orderDiscount / 100)
      : session.orderDiscount;
  final discount = subtotal > 0 ? roundMoney(raw.clamp(0.0, subtotal)) : 0.0;
  final ds = roundMoney(subtotal - discount);
  final keep = subtotal > 0 ? ds / subtotal : 1.0;
  var sum = 0.0;
  for (final i in items) {
    if (i.isTaxable) sum += (i.lineSubtotal * keep).clamp(0.0, double.infinity);
  }
  final g = roundMoney(sum);
  final rows = <(double, double)>[];
  var tax = 0.0, excl = 0.0;
  for (final r in rates) {
    final inc = r.inclusionType == 'inclusive';
    var amount = 0.0, taxable = 0.0;
    if (r.rate > 0 && g > 0) {
      const scale = 100000000;
      final c = BigInt.from((g * 100).round());
      final rr = BigInt.from((r.rate * scale).round());
      final den = BigInt.from(scale) + (inc ? rr : BigInt.zero);
      final num = c * rr;
      var q = num ~/ den;
      final tw = (num % den) * BigInt.two;
      switch (r.roundingMode) {
        case 'truncate':
          break;
        case 'half_even':
          if (tw > den || (tw == den && q.isOdd)) q += BigInt.one;
        default:
          if (tw >= den) q += BigInt.one;
      }
      amount = q.toInt() / 100;
      taxable = inc ? roundMoney(g - amount) : g;
    } else if (r.rate <= 0 && g > 0) {
      // 1.2.0 showed a 0 % rate's base as 0; the spec now shows N.
      taxable = g;
    }
    rows.add((amount, taxable));
    if (session.taxEnabled) {
      tax += amount;
      if (!inc) excl += amount;
    }
  }
  tax = roundMoney(tax);
  excl = roundMoney(excl);
  final total = roundMoney((ds + excl).clamp(0.0, double.infinity));
  final lineTaxes = prorateMoney(session.taxEnabled ? tax : 0,
      [for (final i in items) i.isTaxable ? i.lineSubtotal : 0.0]);
  return (
    subtotal: subtotal,
    discount: discount,
    tax: tax,
    total: total,
    lineTaxes: lineTaxes,
    rows: rows,
  );
}
