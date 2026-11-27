/// One tax rate's contribution to the cart, computed by [CartCalculator].
class TaxLine {
  const TaxLine({
    required this.taxRateId,
    required this.name,
    required this.rate,
    required this.amount, // always computed (regardless of taxEnabled)
    required this.isInclusive,
    required this.taxableAmount,
    this.isCompound = false,
  });

  final int taxRateId;
  final String name;
  final double rate;
  final double amount;
  final bool isInclusive;

  /// "Charge on top of other taxes": charged on the net price plus the
  /// side-by-side taxes.
  final bool isCompound;

  /// Base this rate was applied to: the net (pre-tax, discounted) value of
  /// the taxable lines carrying it — plus the side-by-side taxes for a
  /// compound rate.
  final double taxableAmount;
}

/// Derived totals for the current cart. Immutable snapshot — see
/// [CartCalculator.compute] for the math.
class CartSummary {
  const CartSummary({
    required this.subtotal,
    required this.orderDiscount,
    required this.loyaltyDiscount,
    required this.taxLines,
    this.lineTaxes = const [],
    this.taxNotices = const [],
    required this.taxAmount,
    required this.total,
    required this.taxEnabled,
    required this.pointsToEarn,
    this.pointsRedeemed = 0,
    this.maxRedeemablePoints = 0,
  });

  final double subtotal;
  final double orderDiscount;
  final double loyaltyDiscount; // currency value of redeemed points
  final List<TaxLine> taxLines;

  /// Each cart line's share of [taxAmount] (same order as the cart; zeros
  /// when tax is off). They sum to [taxAmount] exactly.
  final List<double> lineTaxes;

  /// One line per rate that could not be charged ("Not charged: VAT can't
  /// go with Service"), shown on the cart. Empty normally.
  final List<String> taxNotices;
  final double taxAmount;
  final double total;
  final bool taxEnabled;
  final int pointsToEarn; // pts customer will earn for this purchase

  /// Points actually spent on this order — the session's request capped by
  /// [maxRedeemablePoints]. This, not the session value, is what is charged
  /// to the customer's balance.
  final int pointsRedeemed;

  /// The most points this order can take: the smaller of the customer's
  /// balance and what the pre-loyalty total can absorb in whole points.
  final int maxRedeemablePoints;

  static const zero = CartSummary(
    subtotal: 0,
    orderDiscount: 0,
    loyaltyDiscount: 0,
    taxLines: [],
    taxAmount: 0,
    total: 0,
    taxEnabled: true,
    pointsToEarn: 0,
  );
}
