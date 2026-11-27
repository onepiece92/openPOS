import 'package:drift/drift.dart';

import 'package:pos_app/core/database/app_database.dart';
import 'package:pos_app/core/database/daos/orders_dao.dart';
import 'package:pos_app/core/database/tables/orders_table.dart';
import 'package:pos_app/core/database/tables/returns_table.dart';
import 'package:pos_app/core/database/tables/shifts_table.dart';
import 'package:pos_app/core/utils/money.dart';

part 'shifts_dao.g.dart';

/// Thrown when a shift operation does not fit the current shift state:
/// opening while one is open, or closing one that is missing or closed.
class ShiftStateException implements Exception {
  const ShiftStateException(this.message);
  final String message;
  @override
  String toString() => 'ShiftStateException: $message';
}

// ── Result types ─────────────────────────────────────────────────────────
//
// Every amount is already passed through roundMoney.

/// One payment method's slice of a money flow (sales, refunds or voids).
class MethodFlow {
  const MethodFlow({
    required this.count,
    required this.amount,
    required this.tips,
    required this.tax,
  });
  static const zero = MethodFlow(count: 0, amount: 0, tips: 0, tax: 0);

  final int count;

  /// The tip-free part (orders.total, returns.amount, or what a void handed
  /// back of the total).
  final double amount;

  /// The tip part.
  final double tips;

  /// The tax inside [amount]: for sales the order's tax_total, for refunds
  /// and voids the same share of it as [amount] is of the order total.
  final double tax;

  /// Cash that moved: amount + tips.
  double get total => roundMoney(amount + tips);
}

/// A money flow in a window, by payment method (trimmed, lower-case, blank
/// read as cash). Methods with nothing in the window are absent.
class FlowByMethod {
  const FlowByMethod(this.byMethod);
  final Map<String, MethodFlow> byMethod;

  MethodFlow get cash => byMethod['cash'] ?? MethodFlow.zero;
  MethodFlow operator [](String method) => byMethod[method] ?? MethodFlow.zero;

  int get count => byMethod.values.fold(0, (s, m) => s + m.count);
  double get amount =>
      roundMoney(byMethod.values.fold(0.0, (s, m) => s + m.amount));
  double get tips => roundMoney(byMethod.values.fold(0.0, (s, m) => s + m.tips));
  double get tax => roundMoney(byMethod.values.fold(0.0, (s, m) => s + m.tax));
  double get total => roundMoney(amount + tips);
}

/// Everything the close screen shows for one window. See [ShiftsDao] for
/// the rules; in short: sales gross by order time, money out by event time.
class ShiftFigures {
  const ShiftFigures({
    required this.from,
    required this.to,
    required this.sales,
    required this.refunds,
    required this.voids,
    this.taxWeights = const [],
  });

  /// Each tax rate's weight in the window's sales and in its money out
  /// (refunds + voids), from the order_taxes snapshots. [taxByRate] splits
  /// the window's tax figures by them.
  final List<TaxRateWeight> taxWeights;

  /// The window, [from, to).
  final DateTime from;
  final DateTime to;

  /// Orders rung up in the window: completed, refunded and voided alike.
  final FlowByMethod sales;

  /// Refunds handed out in the window.
  final FlowByMethod refunds;

  /// Voids made in the window: what each handed back.
  final FlowByMethod voids;

  // Drawer (cash only).
  double get cashSales => sales.cash.amount;
  double get cashTips => sales.cash.tips;
  double get cashRefunds => refunds.cash.total;
  double get cashVoids => voids.cash.total;

  /// The tip part of [cashRefunds] and [cashVoids]: cash tips handed back.
  /// Shown as its own drawer line so the drawer adds up visibly next to
  /// the tip-free Refunds and Voids above it.
  double get cashTipsReturned =>
      roundMoney(refunds.cash.tips + voids.cash.tips);

  /// opening + cash sales + cash tips − cash refunds − cash voids − paid out.
  double expectedCash({required double openingCash, double paidOut = 0}) =>
      roundMoney(roundMoney(openingCash) +
          cashSales +
          cashTips -
          cashRefunds -
          cashVoids -
          roundMoney(paidOut));

  // Sales − Refunds = Net, all methods (tips are never in these).
  double get grossSales => sales.amount;
  double get refundedSales => roundMoney(refunds.amount + voids.amount);
  double get netSales => roundMoney(grossSales - refundedSales);

  /// Tax on the window's sales, before refunds and voids.
  double get grossTax => sales.tax;

  /// The tax share of the window's refunds and voids.
  double get refundedTax => roundMoney(refunds.tax + voids.tax);

  /// grossTax − refundedTax: the figure to show as tax.
  double get netTax => roundMoney(grossTax - refundedTax);

  /// [grossTax] and [refundedTax] split per tax rate (largest remainder,
  /// each split on its own so both stay ≥ 0), with net = gross − refunded.
  /// The rows add up to [grossTax], [refundedTax] and [netTax] exactly,
  /// even on a day that comes out negative. Rates with nothing in the
  /// window are left out.
  List<ShiftTaxRate> get taxByRate {
    final gross = prorateMoney(
        grossTax, [for (final w in taxWeights) w.sales]);
    final back = prorateMoney(
        refundedTax, [for (final w in taxWeights) w.moneyOut]);
    return [
      for (var i = 0; i < taxWeights.length; i++)
        if (gross[i] != 0 || back[i] != 0)
          ShiftTaxRate(
            name: taxWeights[i].name,
            percent: taxWeights[i].percent,
            isInclusive: taxWeights[i].isInclusive,
            gross: gross[i],
            refunded: back[i],
          ),
    ];
  }

  // Tips, all methods.
  double get tipsCollected => sales.tips;
  double get tipsReturned => roundMoney(refunds.tips + voids.tips);
  double get netTips => roundMoney(tipsCollected - tipsReturned);
}

/// One tax rate (by its order snapshot: trimmed name, percent, inclusive)
/// in a window: its weight in sales and in money out. An empty [name] is
/// tax on orders with no rate rows (CSV imports).
class TaxRateWeight {
  const TaxRateWeight({
    required this.name,
    required this.percent,
    required this.isInclusive,
    required this.sales,
    required this.moneyOut,
  });
  final String name;
  final double percent;
  final bool isInclusive;
  final double sales;
  final double moneyOut;
}

/// One tax rate's share of a window's tax.
class ShiftTaxRate {
  const ShiftTaxRate({
    required this.name,
    required this.percent,
    required this.isInclusive,
    required this.gross,
    required this.refunded,
  });
  final String name;

  /// A fraction, 0.09 for 9 %.
  final double percent;
  final bool isInclusive;
  final double gross;
  final double refunded;
  double get net => roundMoney(gross - refunded);
  bool get isUnnamed => name.isEmpty;
}

/// A computed close: the figures plus the drawer arithmetic.
///
/// Rounding rule (use it everywhere in the EOD flow): every aggregate and
/// [expectedCash] is roundMoney'd here; [countedCash] and [paidOut] are
/// roundMoney'd on input; [overShort] = roundMoney(counted − expected);
/// compare money in whole cents ([overShortCents]), never with `==` on
/// doubles. A close may be uncounted ([countedCash] null): then [counted]
/// is false and [overShort] / [overShortCents] are null.
class ShiftClose {
  const ShiftClose({
    required this.shiftId,
    required this.openingCash,
    required this.paidOut,
    required this.countedCash,
    required this.figures,
  });

  final int shiftId;
  final double openingCash;
  final double paidOut;
  /// The drawer as counted, or null when the close was not counted.
  final double? countedCash;
  final ShiftFigures figures;

  bool get counted => countedCash != null;

  double get expectedCash =>
      figures.expectedCash(openingCash: openingCash, paidOut: paidOut);

  /// counted − expected, or null when not counted.
  double? get overShort {
    final c = countedCash;
    return c == null ? null : roundMoney(c - expectedCash);
  }

  int? get overShortCents {
    final o = overShort;
    return o == null ? null : (o * 100).round();
  }
}

DateTime _wholeSecond(DateTime t) => DateTime.fromMillisecondsSinceEpoch(
    t.millisecondsSinceEpoch ~/ 1000 * 1000);

DateTime _latest(Iterable<DateTime> ts) =>
    ts.reduce((a, b) => a.isAfter(b) ? a : b);

/// Till sessions (open → end-of-day close) and the window aggregates the
/// close is computed from.
///
/// **Windows.** Shift windows are half-open, [from, to), in whole seconds,
/// and contiguous: a shift's window starts where the previous shift's
/// closed (its `closed_at`), or at its own `opened_at` for the first shift
/// ever, and ends at its own `closed_at`. Every sale, refund and void
/// therefore lands in exactly one window — one made in the same second as
/// a close belongs to the next shift. If the clock is set back, `closed_at`
/// is clamped to no earlier than the window start (and `opened_at`), so
/// windows never overlap and nothing is counted twice. Activity stamped
/// before the window start (by a clock that went backwards) falls in an
/// already closed window, whose figures were frozen at its close, or
/// before the first shift ever: either way it is never counted in any
/// close. The close screen warns when the clock is behind.
///
/// **Money in / out — one rule: sales gross by order time, money out by
/// event time.**
///  * Sales: Σ orders.total (and tip, tax) of orders created in the window
///    with status completed, refunded or voided. Held orders were never
///    paid.
///  * Refunds: Σ returns.amount + returns.tip_amount of returns created in
///    the window, under the original order's payment method, whatever the
///    sale's date.
///  * Voids: orders voided in the window (`voided_at`), each handing back
///    total + tip − what earlier refunds already returned.
///  So a 100 sale refunded 20 then voided in one shift nets to 0, and a sale
///  voided in a later shift shows up as money out in that later shift.
///  Voids made before schema v16 have no `voided_at`; they predate every
///  shift and are ignored.
///  * Imported orders are history, not till activity, and are left out of
///    everything here — with their refunds and voids. An import is an
///    order with invoice prefix `IMP` AND no `stock_linked` (see
///    [_notImported]); a shop whose own prefix is IMP still has its sales
///    counted.
@DriftAccessor(tables: [Shifts, Orders, Returns])
class ShiftsDao extends DatabaseAccessor<AppDatabase> with _$ShiftsDaoMixin {
  ShiftsDao(super.db);

  // ── Lifecycle ──────────────────────────────────────────────────────────

  SimpleSelectStatement<$ShiftsTable, Shift> _open() =>
      select(shifts)
        ..where((s) => s.closedAt.isNull())
        ..limit(1);

  /// Opens a new shift and returns its id. Throws [ShiftStateException] if
  /// one is already open — at most one open shift exists at a time (also
  /// enforced by the unique index idx_shifts_one_open).
  Future<int> openShift({required double openingCash, DateTime? openedAt}) =>
      transaction(() async {
        final open = await _open().getSingleOrNull();
        if (open != null) {
          throw ShiftStateException(
              'Shift #${open.id} is still open; close it first');
        }
        return into(shifts).insert(ShiftsCompanion.insert(
          openingCash: Value(roundMoney(openingCash)),
          openedAt: openedAt == null
              ? const Value.absent()
              : Value(_wholeSecond(openedAt)),
        ));
      });

  /// The open shift, or null.
  Future<Shift?> currentShift() => _open().getSingleOrNull();

  /// The most recently closed shift, counted or not.
  Future<Shift?> lastClosedShift() async {
    final rows = await closedShifts(limit: 1);
    return rows.isEmpty ? null : rows.first;
  }

  /// The most recent close whose drawer was counted — its `countedCash` is
  /// the natural default for the next shift's opening cash. Walks
  /// idx_shifts_closed_at newest first and stops at the first counted one.
  Future<Shift?> lastCountedShift() => (select(shifts)
        ..where((s) => s.closedAt.isNotNull() & s.countedCash.isNotNull())
        ..orderBy([
          (s) => OrderingTerm.desc(s.closedAt),
          (s) => OrderingTerm.desc(s.id),
        ])
        ..limit(1))
      .getSingleOrNull();

  /// Closed shifts, newest close first.
  Future<List<Shift>> closedShifts({int limit = 30}) => (select(shifts)
        ..where((s) => s.closedAt.isNotNull())
        ..orderBy([
          (s) => OrderingTerm.desc(s.closedAt),
          (s) => OrderingTerm.desc(s.id),
        ])
        ..limit(limit))
      .get();

  /// Where [shift]'s window starts: the previous shift's close, else its
  /// own opening.
  Future<DateTime> windowStart(Shift shift) async {
    final prev = await (select(shifts)
          ..where((s) => s.id.isSmallerThanValue(shift.id))
          ..orderBy([(s) => OrderingTerm.desc(s.id)])
          ..limit(1))
        .getSingleOrNull();
    return prev?.closedAt ?? shift.openedAt;
  }

  Future<Shift> _require(int id) async {
    final shift = await (select(shifts)..where((s) => s.id.equals(id)))
        .getSingleOrNull();
    if (shift == null) throw ShiftStateException('Shift #$id not found');
    return shift;
  }

  Future<ShiftClose> _compute(Shift shift,
      {DateTime? at, required double paidOut, required double? countedCash}) async {
    final from = await windowStart(shift);
    final to = _latest(
        [_wholeSecond(at ?? DateTime.now()), from, shift.openedAt]);
    return ShiftClose(
      shiftId: shift.id,
      openingCash: shift.openingCash,
      paidOut: roundMoney(paidOut),
      countedCash: countedCash == null ? null : roundMoney(countedCash),
      figures: await figuresForWindow(from, to),
    );
  }

  /// The close of open shift [id] as it would be at [at] (default now),
  /// without writing anything — for the close screen while it is open.
  Future<ShiftClose> previewClose(int id,
          {DateTime? at, double paidOut = 0, double? countedCash}) =>
      transaction(() async {
        final shift = await _require(id);
        return _compute(shift,
            at: shift.closedAt ?? at, paidOut: paidOut, countedCash: countedCash);
      });

  /// Closes shift [id] at [at] (default now; whole seconds; clamped to the
  /// window start / opening if the clock went back). The figures are
  /// computed inside the same transaction as the write, so they cannot be
  /// stale; [summary] is called with them to build the frozen
  /// `summary_text`. Returns what was stored. Pass [countedCash] null for
  /// a close without a count: counted_cash stays NULL, everything else
  /// (expected cash included) is stored as usual.
  ///
  /// Throws [ShiftStateException] if the shift does not exist or is already
  /// closed.
  Future<ShiftClose> closeShift(
    int id, {
    required double? countedCash,
    double paidOut = 0,
    String? notes,
    DateTime? at,
    required String Function(ShiftClose close) summary,
  }) =>
      transaction(() async {
        final shift = await _require(id);
        if (shift.closedAt != null) {
          throw ShiftStateException('Shift #$id is already closed');
        }
        final close = await _compute(shift,
            at: at, paidOut: paidOut, countedCash: countedCash);
        final f = close.figures;
        await (update(shifts)..where((s) => s.id.equals(id))).write(
          ShiftsCompanion(
            closedAt: Value(f.to),
            cashSales: Value(f.cashSales),
            cashTips: Value(f.cashTips),
            cashRefunds: Value(f.cashRefunds),
            cashVoids: Value(f.cashVoids),
            paidOut: Value(close.paidOut),
            expectedCash: Value(close.expectedCash),
            countedCash: Value(close.countedCash),
            netSales: Value(f.netSales),
            summaryText: Value(summary(close)),
            notes: Value(notes),
          ),
        );
        return close;
      });

  // ── Window aggregates ──────────────────────────────────────────────────

  /// Leaves out true imports only: prefix `IMP` and `stock_linked` NULL.
  /// Every sale placed from v16 on has stock_linked = 1 (whatever its
  /// prefix, so a shop that chose "IMP" as its own invoice prefix is still
  /// counted) and an import never has it, while legacy non-import orders
  /// (NULL, any other prefix) stay counted.
  ///
  /// A legacy (pre-v16) shop sale under an IMP prefix is indistinguishable
  /// here from an import without reading audit_log for its `order`/`place`
  /// entry; it is left out of the drawer on purpose. Such a sale predates
  /// every shift anyway, so only its later refund or void could ever land
  /// in a window. The predicate costs nothing extra: it is checked on rows
  /// the index range already found.
  static const _notImported =
      "NOT (o.invoice_prefix = '$kImportedInvoicePrefix' "
      'AND o.stock_linked IS NULL)';
  /// Same bucketing as [OrdersDao.methodSql], on alias `o`.
  static const _method =
      "COALESCE(NULLIF(LOWER(TRIM(o.payment_method)), ''), 'cash')";

  static FlowByMethod _flows(List<QueryRow> rows) => FlowByMethod({
        for (final r in rows)
          r.read<String>('method'): MethodFlow(
            count: r.read<int>('c'),
            amount: roundMoney(r.read<double>('amount')),
            tips: roundMoney(r.read<double>('tips')),
            tax: roundMoney(r.read<double>('tax')),
          ),
      });

  /// Orders rung up in [from, to), gross. One range seek on
  /// idx_orders_created_at.
  Future<FlowByMethod> salesInWindow(DateTime from, DateTime to) async =>
      _flows(await customSelect(
        'SELECT $_method AS method, COUNT(*) AS c, '
        '  COALESCE(SUM(total), 0.0) AS amount, '
        '  COALESCE(SUM(tip_amount), 0.0) AS tips, '
        '  COALESCE(SUM(tax_total), 0.0) AS tax '
        'FROM orders o '
        'WHERE created_at >= ? AND created_at < ? '
        "  AND status IN ('completed', 'refunded', 'voided') "
        '  AND $_notImported '
        'GROUP BY 1',
        variables: [Variable(from), Variable(to)],
        readsFrom: {orders},
      ).get());

  /// Refunds handed out in [from, to), under the original order's method.
  /// A range seek on idx_returns_created_at, then each order by primary key.
  Future<FlowByMethod> refundsInWindow(DateTime from, DateTime to) async =>
      _flows(await customSelect(
        'SELECT $_method AS method, COUNT(*) AS c, '
        '  COALESCE(SUM(r.amount), 0.0) AS amount, '
        '  COALESCE(SUM(r.tip_amount), 0.0) AS tips, '
        '  COALESCE(SUM(CASE WHEN o.total > 0 '
        '    THEN r.amount / o.total * o.tax_total ELSE 0.0 END), 0.0) AS tax '
        'FROM returns r JOIN orders o ON o.id = r.order_id '
        'WHERE r.created_at >= ? AND r.created_at < ? AND $_notImported '
        'GROUP BY 1',
        variables: [Variable(from), Variable(to)],
        readsFrom: {returns, orders},
      ).get());

  /// Voids made in [from, to): each hands back total + tip less what its
  /// earlier refunds returned. A range seek on the partial index
  /// idx_orders_voided_at (only voided rows are in it), then each void's
  /// refunds by idx_returns_order_id.
  Future<FlowByMethod> voidsInWindow(DateTime from, DateTime to) async =>
      _flows(await customSelect(
        'SELECT method, COUNT(*) AS c, '
        '  COALESCE(SUM(amount), 0.0) AS amount, '
        '  COALESCE(SUM(tips), 0.0) AS tips, '
        '  COALESCE(SUM(CASE WHEN total > 0 '
        '    THEN amount / total * tax_total ELSE 0.0 END), 0.0) AS tax '
        'FROM (SELECT $_method AS method, o.total, o.tax_total, '
        '    MAX(0.0, o.total - (SELECT COALESCE(SUM(amount), 0.0) '
        '      FROM returns WHERE order_id = o.id)) AS amount, '
        '    MAX(0.0, o.tip_amount - (SELECT COALESCE(SUM(tip_amount), 0.0) '
        '      FROM returns WHERE order_id = o.id)) AS tips '
        '  FROM orders o '
        '  WHERE o.voided_at IS NOT NULL '
        '    AND o.voided_at >= ? AND o.voided_at < ? '
        "    AND o.status = 'voided' AND $_notImported) "
        'GROUP BY 1',
        variables: [Variable(from), Variable(to)],
        readsFrom: {orders, returns},
      ).get());

  /// Per-rate tax weights over the orders in [source]: a query of
  /// (order_id, f) rows, f being the share of the order's tax that counts
  /// (1 for a sale, refund ÷ total for a refund, …). Each rate is weighted
  /// by Σ its tax × f; tax beyond the order's rows goes to an unnamed rate.
  Future<List<({String name, double pct, bool inc, double w, int first})>>
      _taxWeights(String source, List<Variable> variables) async {
    final rows = await customSelect(
      'WITH s AS ($source) '
      'SELECT TRIM(t.tax_rate_name) AS name, t.tax_rate_percent AS pct, '
      '  t.is_inclusive AS inc, SUM(t.tax_amount * s.f) AS w, '
      '  MIN(t.id) AS first_id '
      'FROM s JOIN order_taxes t ON t.order_id = s.order_id '
      'GROUP BY 1, 2, 3 '
      'UNION ALL '
      "SELECT '' AS name, 0.0 AS pct, 0 AS inc, "
      '  COALESCE(SUM(MAX(0.0, o.tax_total - COALESCE((SELECT SUM(x.tax_amount) '
      '    FROM order_taxes x WHERE x.order_id = o.id), 0.0)) * s.f), 0.0) '
      '    AS w, -1 AS first_id '
      'FROM s JOIN orders o ON o.id = s.order_id',
      variables: variables,
      readsFrom: {orders, returns, attachedDatabase.orderTaxes},
    ).get();
    return [
      for (final r in rows)
        (
          name: r.read<String>('name'),
          pct: r.read<double>('pct'),
          inc: r.read<bool>('inc'),
          w: r.read<double>('w'),
          first: r.read<int>('first_id'),
        ),
    ];
  }

  /// Per-rate tax weights for [from, to): sales, refunds and voids, with
  /// the same windows and shares as the three flows above.
  Future<List<TaxRateWeight>> taxWeightsForWindow(
      DateTime from, DateTime to) async {
    final vars = [Variable(from), Variable(to)];
    final sales = await _taxWeights(
        'SELECT o.id AS order_id, 1.0 AS f FROM orders o '
        'WHERE o.created_at >= ? AND o.created_at < ? '
        "  AND o.status IN ('completed', 'refunded', 'voided') "
        '  AND $_notImported',
        vars);
    final refunds = await _taxWeights(
        'SELECT o.id AS order_id, '
        '  CASE WHEN o.total > 0 THEN r.amount / o.total ELSE 0.0 END AS f '
        'FROM returns r JOIN orders o ON o.id = r.order_id '
        'WHERE r.created_at >= ? AND r.created_at < ? AND $_notImported',
        vars);
    final voids = await _taxWeights(
        'SELECT o.id AS order_id, '
        '  CASE WHEN o.total > 0 THEN MAX(0.0, o.total - '
        '    (SELECT COALESCE(SUM(amount), 0.0) FROM returns '
        '      WHERE order_id = o.id)) / o.total ELSE 0.0 END AS f '
        'FROM orders o '
        'WHERE o.voided_at IS NOT NULL '
        '  AND o.voided_at >= ? AND o.voided_at < ? '
        "  AND o.status = 'voided' AND $_notImported",
        vars);
    // One entry per rate key, in first-written order; the unnamed last.
    final keyed = <String, ({String name, double pct, bool inc, int first})>{};
    final w = <String, List<double>>{};
    void add(List<({String name, double pct, bool inc, double w, int first})>
            rows,
        int slot) {
      for (final r in rows) {
        final key = '${r.name}\u0000${r.pct}\u0000${r.inc}';
        final seen = keyed[key];
        if (seen == null ||
            (r.first >= 0 && (seen.first < 0 || r.first < seen.first))) {
          keyed[key] = (name: r.name, pct: r.pct, inc: r.inc, first: r.first);
        }
        (w[key] ??= [0.0, 0.0])[slot] += r.w;
      }
    }

    add(sales, 0);
    add(refunds, 1);
    add(voids, 1);
    final keys = keyed.keys
        // Float noise from SUM(a × f) must not open an unnamed row.
        .where((k) => keyed[k]!.name.isNotEmpty ||
            w[k]![0] >= 0.005 || w[k]![1] >= 0.005)
        .toList()
      ..sort((a, b) {
        final fa = keyed[a]!.first, fb = keyed[b]!.first;
        if ((fa < 0) != (fb < 0)) return fa < 0 ? 1 : -1;
        return fa.compareTo(fb);
      });
    return [
      for (final k in keys)
        TaxRateWeight(
          name: keyed[k]!.name,
          percent: keyed[k]!.pct,
          isInclusive: keyed[k]!.inc,
          sales: w[k]![0],
          moneyOut: w[k]![1],
        ),
    ];
  }

  /// All three flows for [from, to), with the per-rate tax weights.
  Future<ShiftFigures> figuresForWindow(DateTime from, DateTime to) async =>
      ShiftFigures(
        from: from,
        to: to,
        sales: await salesInWindow(from, to),
        refunds: await refundsInWindow(from, to),
        voids: await voidsInWindow(from, to),
        taxWeights: await taxWeightsForWindow(from, to),
      );
}
