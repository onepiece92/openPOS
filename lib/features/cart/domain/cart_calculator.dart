import 'package:pos_app/core/database/app_database.dart' show TaxRate;
import 'package:pos_app/core/utils/money.dart';
import 'package:pos_app/core/utils/tax_calculator.dart';
import 'package:pos_app/features/cart/domain/cart_item.dart';
import 'package:pos_app/features/cart/domain/cart_session.dart';
import 'package:pos_app/features/cart/domain/cart_summary.dart';

/// Pure cart math — no Riverpod, no DB. Everything the receipt and
/// [placeOrder] need is derived here from plain inputs so it can be
/// unit-tested exhaustively.
///
/// Order of operations:
///   1. subtotal        = Σ line subtotals (unit × qty − line discount)
///   2. order discount  = % or flat, clamped to [0, subtotal]
///   3. each line's net = line subtotal × (1 − discount ratio)   ← prorated
///   4. tax per rate    = rate × Σ net of the taxable lines carrying it,
///                        rounded once per invoice (see [TaxCalculator])
///   5. total           = discounted subtotal + exclusive tax − loyalty
///      (loyalty needs a customer, and never takes more points than the
///      customer has or than the amount due can use)
///
/// Every monetary field on the returned [CartSummary] is passed through
/// [roundMoney] — this is the rounding boundary for the sale flow.
class CartCalculator {
  const CartCalculator._();

  /// [productRates]: product id → that product's own rates (active ones
  /// only; a product with none is left out). Its lines carry those instead
  /// of [selectedRates]. Exempt lines carry no rate either way.
  static CartSummary compute({
    required List<CartItem> items,
    required CartSession session,
    required List<TaxRate> selectedRates,
    Map<int, List<TaxRate>> productRates = const {},
    bool loyaltyEnabled = false,
    double loyaltyEarnRate = 0,
    double loyaltyPointValue = 0,
    int customerLoyaltyPoints = 0,
  }) {
    // 1. Subtotal
    double subtotal = 0;
    for (final item in items) {
      subtotal += item.lineSubtotal;
    }
    subtotal = roundMoney(subtotal);

    // 2. Order-level discount
    final orderDiscount = orderDiscountFor(
      subtotal: subtotal,
      discount: session.orderDiscount,
      isPercent: session.orderDiscountIsPercent,
    );
    final discountedSubtotal = roundMoney(subtotal - orderDiscount);

    // 3. Prorate the order discount across lines so tax is computed on what
    //    the customer actually pays for each line (handles mixed carts of
    //    taxable / non-taxable items correctly).
    final keepRatio = subtotal > 0 ? discountedSubtotal / subtotal : 1.0;
    final netByLine = [
      for (final item in items)
        (item.lineSubtotal * keepRatio).clamp(0.0, double.infinity),
    ];

    // 4. Tax is an invoice-level figure: per rate, applied once to the
    //    summed base of the lines that carry it and rounded once — never
    //    per line, which drifts by a cent per few lines (3 × 0.50 at 13 %
    //    is 0.20, not 3 × 0.07). See [TaxCalculator] for the rules on
    //    several rates (side by side, on top, inclusive together).
    //    Lines carry the sale's rates unless their product has its own
    //    ([productRates]); exempt lines carry none. Lines with the same set
    //    are summed, and the sum is rounded to cents first so that the
    //    printed base times the rate reproduces the printed tax.
    //    TaxLines are always computed, even if taxEnabled is off — the UI
    //    shows the would-be amount greyed out.
    final saleSpecs = [for (final r in selectedRates) _spec(r)];
    final groupKeys = <String>[_key(saleSpecs)];
    final groupSpecs = <List<TaxRateSpec>>[saleSpecs];
    final groupSums = <double>[0];
    final lineGroup = List<int>.filled(items.length, -1);
    for (var i = 0; i < items.length; i++) {
      final item = items[i];
      if (!item.isTaxable) continue;
      final own = productRates[item.productId];
      var g = 0;
      if (own != null && own.isNotEmpty) {
        final specs = [for (final r in own) _spec(r)];
        final key = _key(specs);
        g = groupKeys.indexOf(key);
        if (g < 0) {
          g = groupKeys.length;
          groupKeys.add(key);
          groupSpecs.add(specs);
          groupSums.add(0);
        }
      }
      lineGroup[i] = g;
      groupSums[g] += netByLine[i];
    }
    final computation = TaxCalculator.compute([
      for (var g = 0; g < groupKeys.length; g++)
        TaxGroupInput(
          grossCents: toMinorUnits(groupSums[g]),
          rates: groupSpecs[g],
        ),
    ]);
    // The sale's own rates always show (as a single rate always has);
    // a product's rates show once a line carries them.
    final shownIds = <int>{
      for (var g = 0; g < groupKeys.length; g++)
        if (g == 0 || lineGroup.contains(g))
          for (final r in computation.groupRates[g]) r.id,
    };
    final rateById = <int, TaxRate>{
      for (final r in selectedRates) r.id: r,
      for (final list in productRates.values)
        for (final r in list) r.id: r,
    };
    final taxLines = <TaxLine>[
      for (final spec in TaxCalculator.ordered([
        for (final id in shownIds) _spec(rateById[id]!),
      ]))
        TaxLine(
          taxRateId: spec.id,
          name: rateById[spec.id]!.name,
          rate: rateById[spec.id]!.rate,
          amount: (computation.amountCents[spec.id] ?? 0) / 100,
          isInclusive: spec.isInclusive,
          isCompound: spec.isCompound,
          taxableAmount: (computation.taxableCents[spec.id] ?? 0) / 100,
        ),
    ];

    // A rate the engine had to leave out (an inclusive on-top rate next to
    // an exclusive side-by-side one: old data, a CSV, a held ticket) is
    // never dropped silently — the cart shows it.
    final taxNotices = <String>[];
    for (var g = 0; g < groupKeys.length; g++) {
      if (g != 0 && !lineGroup.contains(g)) continue;
      final applied = {for (final r in computation.groupRates[g]) r.id};
      for (final spec in groupSpecs[g]) {
        if (applied.contains(spec.id)) continue;
        final other = groupSpecs[g]
            .where((r) => !r.isCompound && !r.isInclusive)
            .firstOrNull;
        final notice = 'Not charged: ${rateById[spec.id]!.name} can\'t go '
            'with ${other == null ? 'the other taxes' : rateById[other.id]!.name}';
        if (!taxNotices.contains(notice)) taxNotices.add(notice);
      }
    }

    // Each taxable line's share of its group's tax (the shares sum to the
    // tax total). With one set of rates this is the whole tax prorated over
    // the taxable lines, as it always was.
    final lineTaxes = List<double>.filled(items.length, 0.0);
    if (session.taxEnabled) {
      for (var g = 0; g < groupKeys.length; g++) {
        final idx = [
          for (var i = 0; i < items.length; i++)
            if (lineGroup[i] == g) i
        ];
        if (idx.isEmpty) continue;
        final parts = prorateMoney(computation.groupTotal(g) / 100,
            [for (final i in idx) items[i].lineSubtotal]);
        for (var j = 0; j < idx.length; j++) {
          lineTaxes[idx[j]] = parts[j];
        }
      }
    }

    final taxAmount = session.taxEnabled
        ? roundMoney(taxLines.fold(0.0, (s, l) => s + l.amount))
        : 0.0;
    // Inclusive tax already sits inside the subtotal — only exclusive adds on.
    final exclusiveTax = session.taxEnabled
        ? roundMoney(taxLines
            .where((l) => !l.isInclusive)
            .fold(0.0, (s, l) => s + l.amount))
        : 0.0;

    // 5. Loyalty redemption + total
    //    Points belong to a customer, so no customer means no redemption.
    //    The request is capped by the customer's balance and by the whole
    //    points the amount due can absorb, so none are spent for nothing.
    final due = roundMoney(discountedSubtotal + exclusiveTax);
    var maxRedeemablePoints = 0;
    if (loyaltyEnabled && session.customerId != null && loyaltyPointValue > 0) {
      // The nudge keeps 10 / 0.1 from flooring to 99.
      final absorbable = ((due + 1e-9) / loyaltyPointValue).floor();
      maxRedeemablePoints = absorbable < customerLoyaltyPoints
          ? absorbable
          : customerLoyaltyPoints;
      if (maxRedeemablePoints < 0) maxRedeemablePoints = 0;
    }
    final pointsRedeemed =
        session.loyaltyPointsToRedeem.clamp(0, maxRedeemablePoints);
    final loyaltyDiscount = roundMoney(pointsRedeemed * loyaltyPointValue);
    final total = roundMoney(
      (due - loyaltyDiscount).clamp(0.0, double.infinity),
    );
    // Same nudge as the redemption above: 4.35 × 100 is 434.99999… in
    // binary and must still earn 435.
    final pointsToEarn =
        loyaltyEnabled ? (total * loyaltyEarnRate + 1e-9).floor() : 0;

    return CartSummary(
      subtotal: subtotal,
      orderDiscount: orderDiscount,
      loyaltyDiscount: loyaltyDiscount,
      taxLines: taxLines,
      lineTaxes: lineTaxes,
      taxNotices: taxNotices,
      taxAmount: taxAmount,
      total: total,
      taxEnabled: session.taxEnabled,
      pointsToEarn: pointsToEarn,
      pointsRedeemed: pointsRedeemed,
      maxRedeemablePoints: maxRedeemablePoints,
    );
  }

  /// The order discount taken off [subtotal] (already rounded): [discount]
  /// is a percent when [isPercent], else a flat amount. Clamped to
  /// [0, subtotal] and rounded to the cent. The discount sheet previews
  /// with this, so what it shows is what the cart applies.
  static double orderDiscountFor({
    required double subtotal,
    required double discount,
    required bool isPercent,
  }) {
    if (subtotal <= 0) return 0.0;
    final raw = isPercent ? subtotal * (discount / 100) : discount;
    return roundMoney(raw.clamp(0.0, subtotal));
  }

  static TaxRateSpec _spec(TaxRate r) => TaxRateSpec(
        id: r.id,
        rate: r.rate,
        isInclusive: r.inclusionType == 'inclusive',
        isCompound: r.isCompound,
        roundingMode: _roundingModeFor(r.roundingMode),
      );

  /// One key per set of rates, whatever order they come in.
  static String _key(List<TaxRateSpec> specs) =>
      ({for (final s in specs) s.id}.toList()..sort()).join(',');

  /// Maps the `tax_rates.rounding_mode` column onto [RoundingMode].
  static RoundingMode _roundingModeFor(String raw) => switch (raw) {
        'half_even' => RoundingMode.halfEven,
        'truncate' => RoundingMode.truncate,
        _ => RoundingMode.halfUp,
      };
}
