import 'package:drift/drift.dart';

import 'package:pos_app/core/database/app_database.dart';
import 'package:pos_app/core/database/tables/customers_table.dart';
import 'package:pos_app/core/database/tables/order_items_table.dart';
import 'package:pos_app/core/database/tables/order_taxes_table.dart';
import 'package:pos_app/core/database/tables/orders_table.dart';
import 'package:pos_app/core/database/tables/products_table.dart';
import 'package:pos_app/core/database/tables/returns_table.dart';
import 'package:pos_app/core/utils/money.dart';
import 'package:pos_app/core/utils/percent.dart';

part 'orders_dao.g.dart';

// OrderTaxOverrides table stays in @DriftDatabase for v2 (tax override feature);
// not exposed here because no method on this DAO touches it.
@DriftAccessor(
  tables: [Orders, OrderItems, OrderTaxes, Returns, Customers, Products],
)
class OrdersDao extends DatabaseAccessor<AppDatabase> with _$OrdersDaoMixin {
  OrdersDao(super.db);

  // ── Watch ──────────────────────────────────────────────────────────────

  /// One page of order history, newest first, optionally narrowed by a
  /// search. Pages are keyed on (created_at, id) — pass the last order of
  /// the previous page as [before] — so any order, however old, is reachable
  /// and a sale landing meanwhile cannot shift or repeat rows.
  ///
  /// [search] matches, all through indexes:
  ///  * a bill number as printed — `17`, `#17`, or `2082/83-17` with its
  ///    prefix (rows from before invoice numbers existed match on their id);
  ///  * an invoice prefix on its own (`2082/83`): every bill under it;
  ///  * part of a customer's name, any case.
  /// A search with a decimal point (`1250.50`) is read as an amount and
  /// matches the order total instead; that one reads the whole table.
  Future<List<Order>> historyPage({
    String search = '',
    Order? before,
    int limit = 50,
  }) async {
    final where = <String>[];
    final vars = <Variable>[];
    final q = search.trim();
    if (q.isNotEmpty) {
      final bare = q.startsWith('#') ? q.substring(1).trim() : q;
      final amount = bare.contains('.') ? double.tryParse(bare) : null;
      if (amount != null) {
        where.add('(o.total >= ? AND o.total < ?)');
        vars
          ..add(Variable(amount - 0.005))
          ..add(Variable(amount + 0.005));
      } else {
        final terms = <String>[];
        final number = int.tryParse(bare);
        if (number != null) {
          // The unique index leads with the prefix, so hand it the (few)
          // prefixes in use instead of letting it walk every bill.
          terms
            ..add('(o.invoice_no = ? AND o.invoice_prefix IN '
                '(SELECT DISTINCT invoice_prefix FROM orders))')
            ..add('(o.id = ? AND o.invoice_no IS NULL)');
          vars
            ..add(Variable(number))
            ..add(Variable(number));
        }
        final dash = bare.lastIndexOf('-');
        final prefixed =
            dash > 0 ? int.tryParse(bare.substring(dash + 1).trim()) : null;
        if (prefixed != null) {
          terms.add('(o.invoice_prefix = ? AND o.invoice_no = ?)');
          vars
            ..add(Variable(bare.substring(0, dash).trim()))
            ..add(Variable(prefixed));
        }
        // '' is every un-prefixed bill, so only a real prefix counts.
        terms.add("(o.invoice_prefix = ? AND o.invoice_prefix != '')");
        vars.add(Variable(q));
        terms.add('o.customer_id IN '
            "(SELECT id FROM customers WHERE name LIKE ? ESCAPE '\\')");
        vars.add(Variable('%${_escapeLike(q)}%'));
        where.add('(${terms.join(' OR ')})');
      }
    }
    if (before != null) {
      where.add('(o.created_at, o.id) < (?, ?)');
      vars
        ..add(Variable(before.createdAt))
        ..add(Variable(before.id));
    }
    final rows = await customSelect(
      'SELECT o.* FROM orders o '
      '${where.isEmpty ? '' : 'WHERE ${where.join(' AND ')} '}'
      'ORDER BY o.created_at DESC, o.id DESC LIMIT ?',
      variables: [...vars, Variable(limit)],
      readsFrom: {orders, customers},
    ).get();
    return [for (final r in rows) orders.map(r.data)];
  }

  static String _escapeLike(String s) => s
      .replaceAll(r'\', r'\\')
      .replaceAll('%', r'\%')
      .replaceAll('_', r'\_');

  /// How many orders of any status (voided, refunded and held included)
  /// were created in the period. A size figure for the usage summary, not a
  /// sales figure: for sales use [revenueOrderCountForPeriod].
  Future<int> orderCountForPeriod(DateTime from, DateTime to) async {
    final row = await customSelect(
      'SELECT COUNT(*) AS c FROM orders '
      'WHERE created_at >= ? AND created_at <= ?',
      variables: [Variable(from), Variable(to)],
      readsFrom: {orders},
    ).getSingle();
    return row.read<int>('c');
  }

  /// How many orders have status 'completed', counting no further than
  /// [upTo] — the review reminder only needs to know whether a threshold
  /// has been reached. Partly refunded orders (still 'completed') and
  /// imported ones count; held, voided and fully refunded ones do not.
  ///
  /// No index covers `status`; the LIMIT is what keeps this cheap: SQLite
  /// walks the table in rowid order and stops at the [upTo]-th match, so
  /// once a shop has that many sales it reads about [upTo] rows however
  /// long the history is.
  Future<int> completedOrderCount({required int upTo}) async {
    final row = await customSelect(
      'SELECT COUNT(*) AS c FROM '
      "(SELECT 1 FROM orders WHERE status = 'completed' LIMIT ?)",
      variables: [Variable(upTo)],
      readsFrom: {orders},
    ).getSingle();
    return row.read<int>('c');
  }

  Stream<List<Order>> watchByCustomer(int customerId) => (select(orders)
        ..where((o) => o.customerId.equals(customerId))
        ..orderBy([(o) => OrderingTerm.desc(o.createdAt)]))
      .watch();

  // ── Read ───────────────────────────────────────────────────────────────

  Future<Order?> getById(int id) =>
      (select(orders)..where((o) => o.id.equals(id))).getSingleOrNull();

  Future<List<OrderItem>> getItems(int orderId) =>
      (select(orderItems)..where((i) => i.orderId.equals(orderId))).get();

  /// The order's tax rows in the order they were written (side by side
  /// first, then compound), so every receipt lists them the same way.
  Future<List<OrderTaxe>> getTaxBreakdown(int orderId) =>
      (select(orderTaxes)
            ..where((t) => t.orderId.equals(orderId))
            ..orderBy([(t) => OrderingTerm.asc(t.id)]))
          .get();

  // ── Write ──────────────────────────────────────────────────────────────

  Future<int> insertOrder(OrdersCompanion entry) =>
      into(orders).insert(entry);

  Future<void> insertItems(List<OrderItemsCompanion> items) =>
      batch((b) => b.insertAll(orderItems, items));

  Future<void> insertTaxLines(List<OrderTaxesCompanion> lines) =>
      batch((b) => b.insertAll(orderTaxes, lines));

  /// Marks [id] voided and stamps `voided_at` ([at], default now). The
  /// drawer close finds voids by `voided_at` (idx_orders_voided_at); the
  /// audit entry written by `voidOrder` in features/returns is a record
  /// only, never read for money.
  Future<void> voidOrder(int id, {DateTime? at}) {
    final now = at ?? DateTime.now();
    return (update(orders)..where((o) => o.id.equals(id))).write(
      OrdersCompanion(
        status: const Value('voided'),
        voidedAt: Value(now),
        updatedAt: Value(now),
      ),
    );
  }

  Future<void> refundOrder(int id) => _setStatus(id, 'refunded');

  Future<void> _setStatus(int id, String status) =>
      (update(orders)..where((o) => o.id.equals(id))).write(
        OrdersCompanion(
          status: Value(status),
          updatedAt: Value(DateTime.now()),
        ),
      );

  Future<int> insertReturn(ReturnsCompanion entry) =>
      into(returns).insert(entry);

  /// Next gap-free invoice number within [prefix] (e.g. fiscal year
  /// '2082/83'; '' = no prefix). Call inside the placing transaction.
  Future<int> nextInvoiceNo({String prefix = ''}) async {
    final row = await customSelect(
      'SELECT COALESCE(MAX(invoice_no), 0) + 1 AS n FROM orders '
      'WHERE invoice_prefix = ?',
      variables: [Variable(prefix)],
      readsFrom: {orders},
    ).getSingle();
    return row.read<int>('n');
  }

  /// Records one physical receipt print. Returns the count *before* this
  /// print — 0 means the copy just produced was the original.
  Future<int> incrementPrintCount(int id) => transaction(() async {
        final row = await getById(id);
        final before = row?.printCount ?? 0;
        await (update(orders)..where((o) => o.id.equals(id)))
            .write(OrdersCompanion(printCount: Value(before + 1)));
        return before;
      });

  // ── Refunds ────────────────────────────────────────────────────────────

  /// Everything refunded against [orderId] so far.
  Future<double> refundedTotal(int orderId) async {
    final row = await customSelect(
      'SELECT COALESCE(SUM(amount), 0.0) AS refunded FROM returns '
      'WHERE order_id = ?',
      variables: [Variable(orderId)],
      readsFrom: {returns},
    ).getSingle();
    return row.read<double>('refunded');
  }

  /// The tip already handed back against [orderId].
  Future<double> refundedTipTotal(int orderId) async {
    final row = await customSelect(
      'SELECT COALESCE(SUM(tip_amount), 0.0) AS t FROM returns '
      'WHERE order_id = ?',
      variables: [Variable(orderId)],
      readsFrom: {returns},
    ).getSingle();
    return row.read<double>('t');
  }

  /// True once any refund against [orderId] has put its items back in stock.
  Future<bool> hasRestockedReturn(int orderId) async {
    final row = await (select(returns)
          ..where((r) => r.orderId.equals(orderId) & r.restock.equals(true))
          ..limit(1))
        .getSingleOrNull();
    return row != null;
  }

  // ── Aggregates (for reports) ───────────────────────────────────────────

  /// Orders that still carry revenue, each with `net` = total − refunds and
  /// `kept` = the share of the sale that was not refunded (net ÷ total).
  ///
  /// A refund is netted against the original sale (so it lands on the sale's
  /// date and payment method). Partly refunded orders stay `completed`; a
  /// `refunded` order is fully refunded and carries nothing. The second
  /// branch only matters for rows written before partial refunds existed,
  /// when every refund flipped the status: those count for what was kept.
  ///
  /// Refunds are recorded per order, not per line, so a partial refund is
  /// treated as handing back that share of the whole sale: every figure
  /// derived from the order — revenue, VAT, cost of goods, each product's
  /// sales — is multiplied by `kept`. Voided orders are not in here at all.
  static const _netOrders =
      '(SELECT n.*, '
      '  CASE WHEN n.total > 0 THEN n.net / n.total ELSE 1.0 END AS kept '
      'FROM (SELECT o.id, o.created_at, o.payment_method, o.total, '
      '    o.subtotal, o.discount_total, o.loyalty_discount, o.tax_total, '
      '    ROUND(MAX(0.0, o.total - COALESCE(r.refunded, 0.0)), 2) AS net '
      '  FROM orders o '
      '  LEFT JOIN (SELECT order_id, SUM(amount) AS refunded '
      '    FROM returns GROUP BY order_id) r ON r.order_id = o.id '
      "  WHERE o.status = 'completed' "
      "    OR (o.status = 'refunded' AND r.refunded IS NOT NULL "
      '      AND r.refunded < o.total - 0.005)) n)';

  /// Tips kept in a period: each order's tip less what refunds handed back,
  /// for orders placed in the window (the sale's date, as with revenue).
  /// Voided orders are out, with their refunded tips. Tips are never part
  /// of [totalRevenueForPeriod].
  Future<double> netTipsForPeriod(DateTime from, DateTime to) async {
    final row = await customSelect(
      'SELECT COALESCE(SUM(o.tip_amount - COALESCE('
      '  (SELECT SUM(r.tip_amount) FROM returns r WHERE r.order_id = o.id), '
      '  0.0)), 0.0) AS tips '
      'FROM orders o '
      "WHERE o.status IN ('completed', 'refunded') AND o.tip_amount > 0 "
      // A 'refunded' order with no returns rows (a CSV import of a fully
      // refunded sale) kept nothing, tip included — as in _netOrders.
      "  AND NOT (o.status = 'refunded' AND NOT EXISTS "
      '    (SELECT 1 FROM returns r2 WHERE r2.order_id = o.id)) '
      '  AND o.created_at >= ? AND o.created_at <= ?',
      variables: [Variable(from), Variable(to)],
      readsFrom: {orders, returns},
    ).getSingle();
    return _round2(row.read<double>('tips'));
  }

  /// Revenue for a period, net of refunds.
  Future<double> totalRevenueForPeriod(DateTime from, DateTime to) async {
    final result = await customSelect(
      'SELECT COALESCE(SUM(net), 0.0) as revenue FROM $_netOrders '
      'WHERE created_at >= ? AND created_at <= ?',
      variables: [Variable(from), Variable(to)],
      readsFrom: {orders, returns},
    ).getSingle();
    return result.read<double>('revenue');
  }

  /// How many orders [totalRevenueForPeriod] is the sum of — the history
  /// screen's "Today's orders". It counts the rows of [_netOrders], the set
  /// Reports reads too (Reports takes its own order count from the length
  /// of [completedOrdersInPeriod], not from this method). Completed orders,
  /// partly refunded ones included (each counts once, whatever was handed
  /// back); voided, fully refunded and held orders are not counted.
  Future<int> revenueOrderCountForPeriod(DateTime from, DateTime to) async {
    final row = await customSelect(
      'SELECT COUNT(*) AS c FROM $_netOrders '
      'WHERE created_at >= ? AND created_at <= ?',
      variables: [Variable(from), Variable(to)],
      readsFrom: {orders, returns},
    ).getSingle();
    return row.read<int>('c');
  }

  /// Lightweight projection of revenue-carrying orders in a period, for
  /// chart bucketing. `total` is net of refunds.
  Future<List<({DateTime createdAt, double total})>> completedOrdersInPeriod(
      DateTime from, DateTime to) async {
    final rows = await customSelect(
      'SELECT created_at, net FROM $_netOrders '
      'WHERE created_at >= ? AND created_at <= ? '
      'ORDER BY created_at ASC',
      variables: [Variable(from), Variable(to)],
      readsFrom: {orders, returns},
    ).get();
    return rows
        .map((r) => (
              createdAt: r.read<DateTime>('created_at'),
              total: r.read<double>('net'),
            ))
        .toList();
  }

  /// VAT inside the period's revenue: each order's tax (inclusive and
  /// exclusive alike), scaled by the share of the sale that was kept.
  Future<double> vatCollectedForPeriod(DateTime from, DateTime to) async {
    final row = await customSelect(
      'SELECT COALESCE(SUM(ROUND(tax_total * kept, 2)), 0.0) AS vat '
      'FROM $_netOrders WHERE created_at >= ? AND created_at <= ?',
      variables: [Variable(from), Variable(to)],
      readsFrom: {orders, returns},
    ).getSingle();
    return _round2(row.read<double>('vat'));
  }

  /// [vatCollectedForPeriod] split per tax rate, by the order_taxes
  /// snapshot: one row per (trimmed name, percent, inclusive), so a rate
  /// edited from 9 % to 12 % shows twice and two rates named the same at
  /// the same percent merge. Each rate's weight is Σ its tax × `kept`; tax
  /// on orders with no (or too few) rows — CSV imports — goes to an
  /// unnamed row. The overall figure is split by largest remainder, so the
  /// rows always add up to it exactly. Rows come in first-written order.
  Future<List<TaxRateTotal>> taxByRateForPeriod(
      DateTime from, DateTime to) async {
    final overall = await vatCollectedForPeriod(from, to);
    final rows = await customSelect(
      'SELECT TRIM(t.tax_rate_name) AS name, t.tax_rate_percent AS pct, '
      '  t.is_inclusive AS inc, SUM(t.tax_amount * n.kept) AS w, '
      '  MIN(t.id) AS first_id '
      'FROM order_taxes t JOIN $_netOrders n ON n.id = t.order_id '
      'WHERE n.created_at >= ? AND n.created_at <= ? '
      'GROUP BY 1, 2, 3 ORDER BY first_id',
      variables: [Variable(from), Variable(to)],
      readsFrom: {orders, returns, orderTaxes},
    ).get();
    final unnamed = await customSelect(
      'SELECT COALESCE(SUM(MAX(0.0, n.tax_total - COALESCE(r.rows_tax, 0.0)) '
      '  * n.kept), 0.0) AS w '
      'FROM $_netOrders n '
      'LEFT JOIN (SELECT order_id, SUM(tax_amount) AS rows_tax '
      '  FROM order_taxes GROUP BY order_id) r ON r.order_id = n.id '
      'WHERE n.created_at >= ? AND n.created_at <= ?',
      variables: [Variable(from), Variable(to)],
      readsFrom: {orders, returns, orderTaxes},
    ).getSingle();
    final keys = [
      for (final r in rows)
        (
          name: r.read<String>('name'),
          percent: r.read<double>('pct'),
          inclusive: r.read<bool>('inc'),
          weight: r.read<double>('w'),
        ),
    ];
    // Float noise from SUM(a × kept) must not open an unnamed row.
    final unnamedWeight = unnamed.read<double>('w');
    if (unnamedWeight >= 0.005) {
      keys.add((
        name: '',
        percent: 0.0,
        inclusive: false,
        weight: unnamedWeight,
      ));
    }
    final parts = prorateMoney(overall, [for (final k in keys) k.weight]);
    return [
      for (var i = 0; i < keys.length; i++)
        TaxRateTotal(
          name: keys[i].name,
          percent: keys[i].percent,
          isInclusive: keys[i].inclusive,
          amount: parts[i],
        ),
    ];
  }

  /// What the goods sold in the period cost the shop, from the per-line
  /// `unit_cost` snapshot (quantity × units_per_qty × unit_cost, scaled by
  /// the share of the sale kept). Lines with no cost recorded count as zero;
  /// `uncostedLines` says how many of the `lines` sold that is, so the
  /// caller can show that the figure is incomplete.
  Future<({double cost, int lines, int uncostedLines})> costOfGoodsForPeriod(
      DateTime from, DateTime to) async {
    final row = await customSelect(
      'SELECT '
      '  COALESCE(SUM(n.kept * oi.quantity * oi.units_per_qty * '
      '    COALESCE(oi.unit_cost, 0.0)), 0.0) AS cost, '
      '  COUNT(oi.id) AS lines, '
      '  COALESCE(SUM(oi.unit_cost IS NULL), 0) AS uncosted '
      'FROM order_items oi '
      'JOIN $_netOrders n ON n.id = oi.order_id '
      'WHERE n.created_at >= ? AND n.created_at <= ?',
      variables: [Variable(from), Variable(to)],
      readsFrom: {orderItems, orders, returns},
    ).getSingle();
    return (
      cost: _round2(row.read<double>('cost')),
      lines: row.read<int>('lines'),
      uncostedLines: row.read<int>('uncosted'),
    );
  }

  /// Top-selling products for a period, one row per product (not per name:
  /// a rename or a secondary-unit sale — "Eggs (dozen)" — is still Eggs),
  /// shown under the product's current name.
  ///
  /// `qty` is in the product's main unit (2 dozen = 24). On a partly
  /// refunded order the units still count in full — refunds do not say
  /// which lines came back — while the money is scaled like everything else.
  ///
  /// `sales` is the product's share of sales excluding VAT: its line totals
  /// after their share of the order discount and of any points redeemed,
  /// less the VAT that was inside the prices (inclusive tax), times the
  /// share of the sale kept after refunds. Summed over every product it
  /// equals the dashboard's sales ex-VAT (revenue − VAT collected).
  Future<List<({int productId, String name, int qty, double sales})>>
      topSellingProductsForPeriod(DateTime from, DateTime to,
          {int limit = 5}) async {
    final rows = await customSelect(
      'SELECT oi.product_id, '
      '  COALESCE(p.name, MAX(oi.product_name)) AS name, '
      '  SUM(oi.quantity * oi.units_per_qty) AS qty, '
      '  SUM(n.kept * ('
      '    CASE WHEN n.subtotal > 0 THEN oi.line_total / n.subtotal * '
      '      (n.subtotal - n.discount_total - n.loyalty_discount) '
      '    ELSE 0.0 END '
      // The line's share of the VAT that sat inside the prices. Lines sold
      // before v14 stored no tax share, so those fall back to the line's
      // share of the order.
      '    - COALESCE(it.inclusive, 0.0) * '
      '      CASE WHEN ls.item_tax > 0 THEN oi.tax_amount / ls.item_tax '
      '        WHEN n.subtotal > 0 THEN oi.line_total / n.subtotal '
      '        ELSE 0.0 END)) AS sales '
      'FROM order_items oi '
      'JOIN $_netOrders n ON n.id = oi.order_id '
      'LEFT JOIN products p ON p.id = oi.product_id '
      // Both per-order sums are limited to the period's orders, so a
      // one-day report does not total every tax line and order line ever
      // written before joining to a handful of orders.
      'LEFT JOIN (SELECT t.order_id, SUM(t.tax_amount) AS inclusive '
      '  FROM order_taxes t JOIN orders po ON po.id = t.order_id '
      '  WHERE t.is_inclusive = 1 '
      '    AND po.created_at >= ?1 AND po.created_at <= ?2 '
      '  GROUP BY t.order_id) it ON it.order_id = n.id '
      'LEFT JOIN (SELECT i.order_id, SUM(i.tax_amount) AS item_tax '
      '  FROM order_items i JOIN orders po ON po.id = i.order_id '
      '  WHERE po.created_at >= ?1 AND po.created_at <= ?2 '
      '  GROUP BY i.order_id) ls ON ls.order_id = n.id '
      'WHERE n.created_at >= ?1 AND n.created_at <= ?2 '
      'GROUP BY oi.product_id '
      'ORDER BY qty DESC, sales DESC, oi.product_id '
      'LIMIT ?3',
      variables: [Variable(from), Variable(to), Variable(limit)],
      readsFrom: {orderItems, orders, returns, orderTaxes, products},
    ).get();
    return [
      for (final r in rows)
        (
          productId: r.read<int>('product_id'),
          name: r.read<String>('name'),
          qty: r.read<double>('qty').round(),
          sales: _round2(r.read<double>('sales')),
        ),
    ];
  }

  static double _round2(double v) => (v * 100).roundToDouble() / 100;

  /// The distinct tax names charged on revenue-carrying orders in the
  /// period (at most [limit] — callers only need "none, one or several").
  Future<List<String>> taxNamesForPeriod(DateTime from, DateTime to,
      {int limit = 2}) async {
    final rows = await customSelect(
      'SELECT DISTINCT TRIM(t.tax_rate_name) AS name '
      'FROM orders o JOIN order_taxes t ON t.order_id = o.id '
      'WHERE o.created_at >= ? AND o.created_at <= ? '
      "  AND o.status IN ('completed', 'refunded') "
      "  AND TRIM(t.tax_rate_name) != '' "
      'LIMIT ?',
      variables: [Variable(from), Variable(to), Variable(limit)],
      readsFrom: {orders, orderTaxes},
    ).get();
    return [for (final r in rows) r.read<String>('name')];
  }

  /// `payment_method` as one bucket per method: trimmed, lower-case, blank
  /// read as cash. The app always writes clean values; this folds rows from
  /// older CSV imports ('Cash', ' cash', '').
  static const methodSql =
      "COALESCE(NULLIF(LOWER(TRIM(payment_method)), ''), 'cash')";

  /// Payment method breakdown for a period, net of refunds.
  /// Returns [{method, count, total}].
  Future<List<Map<String, dynamic>>> paymentBreakdownForPeriod(
      DateTime from, DateTime to) async {
    final rows = await customSelect(
      'SELECT $methodSql AS payment_method, '
      '  COUNT(*) as count, SUM(net) as total '
      'FROM $_netOrders '
      'WHERE created_at >= ? AND created_at <= ? '
      'GROUP BY 1',
      variables: [Variable(from), Variable(to)],
      readsFrom: {orders, returns},
    ).get();
    return rows
        .map((r) => {
              'method': r.read<String>('payment_method'),
              'count': r.read<int>('count'),
              'total': r.read<double>('total'),
            })
        .toList();
  }

  /// productId → units sold since [since], in the product's main unit
  /// (2 dozen = 24), over completed orders only — voided, refunded and held
  /// orders are left out so the "most sold" ranking reflects realised sales.
  ///
  /// A one-off read bounded by date: it walks only the recent slice of
  /// orders, and nothing re-runs it when a sale lands or a receipt prints.
  Future<Map<int, int>> productSalesCounts({required DateTime since}) async {
    final rows = await customSelect(
      'SELECT oi.product_id, '
      '  CAST(ROUND(SUM(oi.quantity * oi.units_per_qty)) AS INTEGER) '
      '    AS total_sold '
      'FROM orders o '
      'JOIN order_items oi ON oi.order_id = o.id '
      "WHERE o.created_at >= ? AND o.status = 'completed' "
      'GROUP BY oi.product_id',
      variables: [Variable(since)],
      readsFrom: {orderItems, orders},
    ).get();
    return {
      for (final row in rows)
        row.read<int>('product_id'): row.read<int>('total_sold'),
    };
  }

  /// One page of the CSV exports: up to [limit] orders, newest first, one
  /// row per order line (a single row with NULL item columns for an order
  /// that has none), each with its customer's name and its product's
  /// current SKU. Pass the last row's (`created_at`, `o_id`) as [before]
  /// for the next page; an empty result means the history is exhausted.
  Future<List<QueryRow>> ordersWithItemsPage({
    ({DateTime createdAt, int id})? before,
    int limit = 500,
  }) {
    return customSelect(
      'SELECT '
      'o.id as o_id, o.status, o.subtotal as o_subtotal, o.tax_total, o.discount_total as o_discount, o.total as o_total, o.tip_amount as o_tip, '
      'o.payment_method, o.tendered_amount, o.change_amount, o.customer_id, o.notes, o.created_at, '
      'o.invoice_no, o.invoice_prefix, '
      'oi.id as item_id, oi.product_id, oi.product_name, oi.unit_price, oi.quantity, oi.discount as item_discount, '
      'oi.tax_amount as item_tax, oi.line_total, '
      'c.name as customer_name, p.sku as product_sku, '
      // The order's tax rows, written order: name US pct US amount, RS
      // between rows (see [formatTaxBreakdown]).
      '(SELECT GROUP_CONCAT(x.v, char(30)) FROM (SELECT '
      "  TRIM(t.tax_rate_name) || char(31) || t.tax_rate_percent "
      '  || char(31) || t.tax_amount AS v FROM order_taxes t '
      '  WHERE t.order_id = o.id ORDER BY t.id) x) AS tax_breakdown '
      'FROM (SELECT * FROM orders '
      '${before == null ? '' : 'WHERE (created_at, id) < (?, ?) '}'
      '  ORDER BY created_at DESC, id DESC LIMIT ?) o '
      'LEFT JOIN order_items oi ON o.id = oi.order_id '
      'LEFT JOIN customers c ON o.customer_id = c.id '
      'LEFT JOIN products p ON p.id = oi.product_id '
      'ORDER BY o.created_at DESC, o.id DESC, oi.id',
      variables: [
        if (before != null) ...[
          Variable(before.createdAt),
          Variable(before.id),
        ],
        Variable(limit),
      ],
      readsFrom: {orders, orderItems, customers, products, orderTaxes},
    ).get();
  }

  /// The `tax_breakdown` column of [ordersWithItemsPage] as the CSV shows
  /// it: `CGST 9%=111.11; SGST 9%=111.11` (empty when the order has no
  /// tax rows).
  static String formatTaxBreakdown(String? raw) {
    if (raw == null || raw.isEmpty) return '';
    return [
      for (final row in raw.split('\u001e'))
        if (row.split('\u001f') case [final name, final pct, final amount])
          '$name ${formatRatePercent(double.tryParse(pct) ?? 0)}='
              '${(double.tryParse(amount) ?? 0).toStringAsFixed(2)}',
    ].join('; ');
  }
}

/// One tax rate's share of a period's tax, keyed by the order snapshot.
/// An empty [name] is tax on orders that carry no rate rows (CSV imports).
class TaxRateTotal {
  const TaxRateTotal({
    required this.name,
    required this.percent,
    required this.isInclusive,
    required this.amount,
  });

  final String name;

  /// As stored: a fraction, 0.09 for 9 %.
  final double percent;
  final bool isInclusive;
  final double amount;

  bool get isUnnamed => name.isEmpty;
}
