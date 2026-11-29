// Exact-arithmetic reference for the cart maths. Everything is in cents held
// as BigInt rationals, so no float error can hide in the oracle. It states
// the rules independently of CartCalculator: tax is worked out once per
// invoice and per rate, on the summed base of the lines carrying it.
// Inclusive rates are backed out together (F_inc = 1 + Σ k), exclusive
// side-by-side rates are charged on N, compound ones on N + the
// side-by-side taxes.
import 'package:pos_app/core/database/app_database.dart' show TaxRate;

class Frac {
  Frac(BigInt n, BigInt d)
      : n = d.isNegative ? -n : n,
        d = d.isNegative ? -d : d;
  Frac.i(int v) : this(BigInt.from(v), BigInt.one);
  final BigInt n;
  final BigInt d;
  Frac operator +(Frac o) => Frac(n * o.d + o.n * d, d * o.d);
  Frac operator -(Frac o) => Frac(n * o.d - o.n * d, d * o.d);
  Frac operator *(Frac o) => Frac(n * o.n, d * o.d);
  Frac operator /(Frac o) => Frac(n * o.d, d * o.n);
  bool get isNeg => n.isNegative;
  BigInt floor() {
    final q = n ~/ d; // truncates toward zero
    return (n.isNegative && q * d != n) ? q - BigInt.one : q;
  }

  /// mode: half_up | half_even | truncate (non-negative values only)
  BigInt round(String mode) {
    final fl = floor();
    final rem = this - Frac(fl, BigInt.one); // in [0,1)
    final twice = rem.n * BigInt.two;
    switch (mode) {
      case 'truncate':
        return fl;
      case 'half_even':
        if (twice == rem.d) return fl.isEven ? fl : fl + BigInt.one;
        return twice > rem.d ? fl + BigInt.one : fl;
      default:
        return twice >= rem.d ? fl + BigInt.one : fl;
    }
  }
}

class RefLine {
  RefLine(this.priceCents, this.qty, this.taxable,
      [this.discCents = 0, this.ownRates]);
  final int priceCents;
  final int qty;
  final bool taxable;
  final int discCents;

  /// The product's own rates (per-product override), or null for the
  /// sale's rates.
  final List<RefRate>? ownRates;
  int get sub => priceCents * qty - discCents;
}

class RefRate {
  RefRate(this.id, this.bp, this.inclusive, this.mode,
      {this.compound = false});
  final int id;
  final int bp; // basis points: 1300 = 13 %
  final bool inclusive;
  final String mode;
  final bool compound;
  TaxRate toRate() => TaxRate(
        id: id,
        name: 'T$id',
        rate: bp / 10000.0,
        inclusionType: inclusive ? 'inclusive' : 'exclusive',
        roundingMode: mode,
        isCompound: compound,
        isActive: true,
        createdAt: DateTime(2026, 1, 1),
        updatedAt: DateTime(2026, 1, 1),
      );
}

class RefResult {
  int subtotal = 0, discount = 0, taxAmount = 0, exclusiveTax = 0;
  int loyalty = 0, total = 0, pointsRedeemed = 0, pointsEarn = 0;
  int inclusiveTax = 0;

  /// Per rate in the order the sale's rates were given (0 when no group
  /// carries one).
  List<int> taxLineAmounts = [];
  List<int> taxables = [];

  /// Every rate applied anywhere (sale's and products' own), by id.
  Map<int, int> amountById = {};
  Map<int, int> taxableById = {};
  Map<int, bool> inclusiveById = {};

  /// The exact taxable base sits within a hundred-thousandth of a cent of a
  /// half-cent. `roundMoney` deliberately treats such values as the half
  /// (its float-noise allowance), so either neighbour is acceptable there.
  bool baseOnHalfCent = false;
}

/// The sale rules: order discount prorated over lines, invoice-level tax,
/// loyalty redeemed after tax, points earned on the amount actually paid.
/// [discPermille]: percent discount ×10 (333 = 33.3 %), or null for flat.
RefResult refCompute({
  required List<RefLine> lines,
  required List<RefRate> rates,
  int? discPermille,
  int flatDiscCents = 0,
  bool taxEnabled = true,
  bool loyalty = false,
  bool hasCustomer = false,
  int pvCents = 0,
  int balance = 0,
  int request = 0,
  int earnNum = 0,
  int earnDen = 1, // earn rate = earnNum/earnDen points per currency unit
}) {
  final r = RefResult();
  final s = lines.fold<int>(0, (a, l) => a + l.sub);
  r.subtotal = s;
  var d = 0;
  if (s > 0) {
    if (discPermille != null) {
      d = (Frac.i(s) * Frac.i(discPermille) / Frac.i(1000))
          .round('half_up')
          .toInt();
    } else {
      d = flatDiscCents;
    }
    if (d < 0) d = 0;
    if (d > s) d = s;
  }
  r.discount = d;
  final ds = s - d;
  // Lines are grouped by the rates they carry: the sale's, or the
  // product's own. A group's base is what its taxable lines come to after
  // their share of the order discount, summed, then rounded once to cents.
  String keyOf(List<RefRate> rs) =>
      ({for (final r in rs) r.id}.toList()..sort()).join(',');
  final groupRates = <String, List<RefRate>>{keyOf(rates): rates};
  final groupBase = <String, Frac>{keyOf(rates): Frac.i(0)};
  if (s > 0) {
    for (final l in lines) {
      if (!l.taxable) continue;
      final own = l.ownRates;
      final rs = (own != null && own.isNotEmpty) ? own : rates;
      final key = keyOf(rs);
      groupRates.putIfAbsent(key, () => rs);
      final net = Frac.i(l.sub) * Frac.i(ds) / Frac.i(s);
      if (net.isNeg) continue;
      groupBase[key] = (groupBase[key] ?? Frac.i(0)) + net;
    }
  }
  final keys = groupRates.keys.toList();
  final gCents = <String, BigInt>{};
  for (final key in keys) {
    final base = groupBase[key] ?? Frac.i(0);
    gCents[key] = base.round('half_up');
    final rem = base - Frac(base.floor(), BigInt.one);
    final off = (rem.n * BigInt.two - rem.d).abs();
    if (off != BigInt.zero && off * BigInt.from(100000) < rem.d) {
      r.baseOnHalfCent = true;
    }
  }
  // Rates per group (deduplicated; an inclusive compound rate next to an
  // exclusive side-by-side one is ignored).
  List<RefRate> valid(List<RefRate> rs) {
    final seen = <int>{};
    final out = [for (final x in rs) if (seen.add(x.id)) x];
    final bad = out.any((x) => x.compound && x.inclusive) &&
        out.any((x) => !x.compound && !x.inclusive);
    return bad ? [for (final x in out) if (!(x.compound && x.inclusive)) x] : out;
  }

  final vr = {for (final key in keys) key: valid(groupRates[key]!)};
  Frac rf(RefRate x) => Frac.i(x.bp) / Frac.i(10000);
  // Weight of each rate in each group: k_s = r, k_c = r(1 + Σ side rates).
  Frac kOf(RefRate x, List<RefRate> rs) {
    if (!x.compound) return rf(x);
    var sum = Frac.i(0);
    for (final y in rs) {
      if (!y.compound) sum = sum + rf(y);
    }
    return rf(x) * (Frac.i(1) + sum);
  }

  // Exact share split (largest remainder, earliest on ties).
  List<BigInt> split(BigInt amount, List<Frac> w) {
    var tot = Frac.i(0);
    for (final x in w) {
      tot = tot + x;
    }
    if (amount <= BigInt.zero || tot.n == BigInt.zero) {
      return [for (final _ in w) BigInt.zero];
    }
    final exact = [for (final x in w) Frac(amount, BigInt.one) * x / tot];
    final parts = [for (final e in exact) e.floor()];
    var left = amount - parts.fold(BigInt.zero, (a, b) => a + b);
    final rems = [for (var i = 0; i < w.length; i++) exact[i] - Frac(parts[i], BigInt.one)];
    final order = [for (var i = 0; i < w.length; i++) i]
      ..sort((a, b) {
        final c = (rems[b] - rems[a]);
        if (c.n != BigInt.zero) return c.isNeg ? -1 : 1;
        return a.compareTo(b);
      });
    for (final i in order) {
      if (left <= BigInt.zero) break;
      if (w[i].n == BigInt.zero) continue;
      parts[i] += BigInt.one;
      left -= BigInt.one;
    }
    return parts;
  }

  final all = <int, RefRate>{};
  for (final key in keys) {
    for (final x in vr[key]!) {
      all.putIfAbsent(x.id, () => x);
    }
  }
  final amount = <int, BigInt>{};
  final share = {for (final key in keys) key: <int, BigInt>{}};
  void settle(RefRate x, Frac Function(String key) weight) {
    final carrying = [for (final key in keys) if (vr[key]!.any((y) => y.id == x.id)) key];
    final w = [for (final key in carrying) weight(key)];
    var raw = Frac.i(0);
    for (final v in w) {
      raw = raw + v;
    }
    amount[x.id] = raw.round(x.mode);
    final parts = split(amount[x.id]!, w);
    for (var i = 0; i < carrying.length; i++) {
      share[carrying[i]]![x.id] = parts[i];
    }
  }

  for (final x in all.values.where((x) => x.inclusive)) {
    settle(x, (key) {
      var fInc = Frac.i(1);
      for (final y in vr[key]!) {
        if (y.inclusive) fInc = fInc + kOf(y, vr[key]!);
      }
      return Frac(gCents[key]!, BigInt.one) * kOf(x, vr[key]!) / fInc;
    });
  }
  final n = <String, BigInt>{};
  for (final key in keys) {
    var v = gCents[key]!;
    for (final y in vr[key]!) {
      if (y.inclusive) v -= share[key]![y.id]!;
    }
    n[key] = v;
  }
  for (final x in all.values.where((x) => !x.inclusive && !x.compound)) {
    settle(x, (key) => Frac(n[key]!, BigInt.one) * rf(x));
  }
  BigInt sideOf(String key) {
    var v = BigInt.zero;
    for (final y in vr[key]!) {
      if (!y.compound) v += share[key]![y.id]!;
    }
    return v;
  }

  for (final x in all.values.where((x) => !x.inclusive && x.compound)) {
    settle(x, (key) => Frac(n[key]! + sideOf(key), BigInt.one) * rf(x));
  }
  final taxable = <int, BigInt>{};
  for (final x in all.values) {
    var v = BigInt.zero;
    for (final key in keys) {
      if (!vr[key]!.any((y) => y.id == x.id)) continue;
      v += x.compound ? n[key]! + sideOf(key) : n[key]!;
    }
    taxable[x.id] = v;
  }
  r.amountById = {for (final e in amount.entries) e.key: e.value.toInt()};
  r.taxableById = {for (final e in taxable.entries) e.key: e.value.toInt()};
  r.inclusiveById = {for (final x in all.values) x.id: x.inclusive};
  for (final rate in rates) {
    r.taxLineAmounts.add(r.amountById[rate.id] ?? 0);
    r.taxables.add(r.taxableById[rate.id] ?? 0);
  }
  if (taxEnabled) {
    for (final e in r.amountById.entries) {
      r.taxAmount += e.value;
      if (r.inclusiveById[e.key]!) {
        r.inclusiveTax += e.value;
      } else {
        r.exclusiveTax += e.value;
      }
    }
  }
  final due = ds + r.exclusiveTax;
  var maxPts = 0;
  if (loyalty && hasCustomer && pvCents > 0) {
    maxPts = due ~/ pvCents;
    if (balance < maxPts) maxPts = balance;
    if (maxPts < 0) maxPts = 0;
  }
  r.pointsRedeemed = request.clamp(0, maxPts);
  r.loyalty = r.pointsRedeemed * pvCents;
  r.total = due - r.loyalty;
  if (r.total < 0) r.total = 0;
  r.pointsEarn = loyalty
      ? (Frac.i(r.total) * Frac.i(earnNum) / Frac.i(earnDen * 100))
          .floor()
          .toInt()
      : 0;
  return r;
}

int cents(double v) => (v * 100).round();

/// True when [v] is exactly the double nearest to a 2-decimal number.
bool isClean2dp(double v) => v == cents(v) / 100;
