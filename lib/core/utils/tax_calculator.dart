/// Invoice-level tax maths for one or more rates, in whole minor units.
///
/// The rules (see the multi-tax spec):
/// * Every rate is worked out once per invoice and rounded once, with its
///   own rounding mode — never per line, never one combined figure that is
///   then split.
/// * Rates combine side by side: each is charged on the net price N.
///   A *compound* rate ("charge on top of other taxes") is charged on
///   N + the side-by-side taxes. Compound rates never stack on each other,
///   so the amounts never depend on order.
/// * Inclusive rates are backed out of the price together, with one
///   combined factor: two 9 % inclusive rates on 100.00 are 7.63 + 7.63,
///   not 8.26 + 8.26.
/// * Lines can carry different rate sets (per-product rates). Lines with
///   the same set form a [TaxGroupInput]. A rate's base is the sum over the
///   groups that carry it; its rounded amount is then split back to those
///   groups by largest remainder, so every figure is a sum of whole cents.
///
/// All arithmetic is exact (BigInt rationals), so the result never hinges
/// on a double landing a hair under a half-cent.
library;

import 'package:pos_app/core/utils/money.dart';

export 'package:pos_app/core/utils/money.dart' show RoundingMode;

/// The rate scale: 0.0825 → 8 250 000.
const int kTaxRateScale = 100000000;

/// One tax rate as the engine sees it.
class TaxRateSpec {
  const TaxRateSpec({
    required this.id,
    required this.rate,
    required this.isInclusive,
    this.isCompound = false,
    this.roundingMode = RoundingMode.halfUp,
  });

  final int id;

  /// As a fraction: 0.13 for 13 %.
  final double rate;
  final bool isInclusive;
  final bool isCompound;
  final RoundingMode roundingMode;

  BigInt get _scaled {
    if (!rate.isFinite || rate <= 0) return BigInt.zero;
    return BigInt.from((rate * kTaxRateScale).round());
  }
}

/// A set of lines that carry the same rates: their summed taxable amount
/// (after the order discount) in minor units, and the rates.
class TaxGroupInput {
  const TaxGroupInput({required this.grossCents, required this.rates});
  final int grossCents;
  final List<TaxRateSpec> rates;
}

/// What [TaxCalculator.compute] returns. Amounts are in minor units.
class TaxComputation {
  TaxComputation._(this.amountCents, this.taxableCents, this.groupShares,
      this.groupRates);

  /// Rate id → its rounded tax for the whole invoice.
  final Map<int, int> amountCents;

  /// Rate id → the base it was charged on (side-by-side: N; compound:
  /// N + the side-by-side taxes).
  final Map<int, int> taxableCents;

  /// Per group (same order as the input): rate id → that group's share of
  /// the rate's rounded tax. A group's shares of a rate sum, over groups,
  /// to [amountCents] exactly.
  final List<Map<int, int>> groupShares;

  /// Per group: the rates actually applied, in display order (side by side
  /// first, then compound; by id within each). An invalid mix leaves the
  /// offending rate out.
  final List<List<TaxRateSpec>> groupRates;

  /// A group's total tax in minor units.
  int groupTotal(int g) => groupShares[g].values.fold(0, (s, v) => s + v);
}

class TaxCalculator {
  const TaxCalculator._();

  /// R1 display order, duplicates removed: side by side first, then
  /// compound; by id within each.
  static List<TaxRateSpec> ordered(Iterable<TaxRateSpec> rates) {
    final byId = <int, TaxRateSpec>{};
    for (final r in rates) {
      byId.putIfAbsent(r.id, () => r);
    }
    final list = byId.values.toList()
      ..sort((a, b) {
        if (a.isCompound != b.isCompound) return a.isCompound ? 1 : -1;
        return a.id.compareTo(b.id);
      });
    return list;
  }

  /// True when [rates] hold the one combination that cannot be priced: an
  /// inclusive compound rate together with an exclusive side-by-side rate
  /// (the price would hold tax on a charge only added later).
  static bool isInvalidMix(Iterable<TaxRateSpec> rates) =>
      rates.any((r) => r.isCompound && r.isInclusive) &&
      rates.any((r) => !r.isCompound && !r.isInclusive);

  /// The rates of a group that are actually applied: ordered, deduplicated,
  /// and with inclusive compound rates dropped when they meet an exclusive
  /// side-by-side rate.
  static List<TaxRateSpec> applicable(Iterable<TaxRateSpec> rates) {
    final list = ordered(rates);
    if (!isInvalidMix(list)) return list;
    return [
      for (final r in list)
        if (!(r.isCompound && r.isInclusive)) r
    ];
  }

  /// Works out every rate over every group. See the library comment.
  static TaxComputation compute(List<TaxGroupInput> groups) {
    final s = BigInt.from(kTaxRateScale);
    final s2 = s * s;
    final rates = [for (final g in groups) applicable(g.rates)];
    final specs = <int, TaxRateSpec>{};
    for (final list in rates) {
      for (final r in list) {
        specs.putIfAbsent(r.id, () => r);
      }
    }
    final shares = [for (final _ in groups) <int, int>{}];
    final amounts = <int, int>{};
    final taxables = <int, int>{};

    // Per group: k (in S² units) for each rate, and F_inc.
    final k = <Map<int, BigInt>>[];
    final f = <BigInt>[];
    for (final list in rates) {
      var rs = BigInt.zero; // Σ side-by-side rates (S units)
      for (final r in list) {
        if (!r.isCompound) rs += r._scaled;
      }
      final kg = <int, BigInt>{
        for (final r in list)
          r.id: r.isCompound ? r._scaled * (s + rs) : r._scaled * s,
      };
      var fg = s2;
      for (final r in list) {
        if (r.isInclusive) fg += kg[r.id]!;
      }
      k.add(kg);
      f.add(fg);
    }

    // Groups carrying rate [id], with each one's weight.
    void settle(int id, List<_Frac> weights) {
      final spec = specs[id]!;
      var raw = _Frac.zero;
      for (final w in weights) {
        raw = raw + w;
      }
      final total = raw.round(spec.roundingMode);
      amounts[id] = total;
      final split = _split(total, weights);
      for (var g = 0; g < groups.length; g++) {
        if (rates[g].any((r) => r.id == id)) shares[g][id] = split[g];
      }
    }

    // 1. Inclusive rates, backed out together: t = round(G·k / F_inc).
    final inclusiveIds = [
      for (final r in specs.values)
        if (r.isInclusive) r.id
    ];
    for (final id in inclusiveIds) {
      settle(id, [
        for (var g = 0; g < groups.length; g++)
          k[g].containsKey(id)
              ? _Frac(BigInt.from(groups[g].grossCents) * k[g][id]!, f[g])
              : _Frac.zero,
      ]);
    }

    // 2. N per group: what is left once its inclusive shares are out.
    final net = <int>[
      for (var g = 0; g < groups.length; g++)
        groups[g].grossCents -
            [
              for (final r in rates[g])
                if (r.isInclusive) shares[g][r.id]!
            ].fold(0, (a, b) => a + b),
    ];

    // 3. Exclusive side-by-side: round(Σ N · r).
    for (final r in specs.values) {
      if (r.isInclusive || r.isCompound) continue;
      settle(r.id, [
        for (var g = 0; g < groups.length; g++)
          k[g].containsKey(r.id)
              ? _Frac(BigInt.from(net[g]) * r._scaled, s)
              : _Frac.zero,
      ]);
    }

    // The side-by-side taxes each group carries (rounded shares).
    final side = <int>[
      for (var g = 0; g < groups.length; g++)
        [
          for (final r in rates[g])
            if (!r.isCompound) shares[g][r.id]!
        ].fold(0, (a, b) => a + b),
    ];

    // 4. Exclusive compound: round(Σ (N + side-by-side taxes) · r).
    for (final r in specs.values) {
      if (r.isInclusive || !r.isCompound) continue;
      settle(r.id, [
        for (var g = 0; g < groups.length; g++)
          k[g].containsKey(r.id)
              ? _Frac(BigInt.from(net[g] + side[g]) * r._scaled, s)
              : _Frac.zero,
      ]);
    }

    // 5. The bases shown on the receipt.
    for (final r in specs.values) {
      var base = 0;
      for (var g = 0; g < groups.length; g++) {
        if (!k[g].containsKey(r.id)) continue;
        base += r.isCompound ? net[g] + side[g] : net[g];
      }
      taxables[r.id] = base;
    }

    return TaxComputation._(amounts, taxables, shares, rates);
  }

  /// Splits [amount] (≥ 0) across exact [weights] by largest remainder,
  /// earliest first on a tie. All-zero weights get nothing.
  static List<int> _split(int amount, List<_Frac> weights) {
    var total = _Frac.zero;
    for (final w in weights) {
      total = total + w;
    }
    if (amount <= 0 || total.isZero) {
      return List<int>.filled(weights.length, 0);
    }
    final a = BigInt.from(amount);
    final parts = <int>[];
    final rems = <_Frac>[];
    for (final w in weights) {
      // exact = amount · w / total
      final num = a * w.n * total.d;
      final den = w.d * total.n;
      final q = num ~/ den;
      parts.add(q.toInt());
      rems.add(_Frac(num - q * den, den));
    }
    var left = amount - parts.fold(0, (s, p) => s + p);
    final order = [for (var i = 0; i < parts.length; i++) i]
      ..sort((x, y) {
        final c = rems[y].compareTo(rems[x]);
        return c != 0 ? c : x.compareTo(y);
      });
    for (final i in order) {
      if (left <= 0) break;
      if (weights[i].isZero) continue;
      parts[i]++;
      left--;
    }
    return parts;
  }
}

/// A non-negative exact fraction.
class _Frac {
  _Frac(this.n, this.d);
  static final zero = _Frac(BigInt.zero, BigInt.one);
  final BigInt n;
  final BigInt d;

  bool get isZero => n == BigInt.zero;

  _Frac operator +(_Frac o) {
    if (o.isZero) return this;
    if (isZero) return o;
    if (d == o.d) return _Frac(n + o.n, d);
    return _Frac(n * o.d + o.n * d, d * o.d);
  }

  int compareTo(_Frac o) => (n * o.d).compareTo(o.n * d);

  int round(RoundingMode mode) {
    if (n <= BigInt.zero) return 0;
    var q = n ~/ d;
    final twice = (n % d) * BigInt.two;
    switch (mode) {
      case RoundingMode.truncate:
        break;
      case RoundingMode.halfUp:
        if (twice >= d) q += BigInt.one;
      case RoundingMode.halfEven:
        if (twice > d || (twice == d && q.isOdd)) q += BigInt.one;
    }
    return q.toInt();
  }
}

/// Whole minor units of an amount that has passed through [roundMoney].
int toMinorUnits(double amount) => (roundMoney(amount) * 100).round();
