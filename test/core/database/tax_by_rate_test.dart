// Per-rate tax in reports and the end of day (multi-tax spec R4–R6): every
// split comes from the overall figure the app already shows, by largest
// remainder, so the per-rate rows always add up to it.
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';

import 'package:pos_app/core/database/app_database.dart';
import 'package:pos_app/core/database/daos/orders_dao.dart' show TaxRateTotal;
import 'package:pos_app/core/database/daos/shifts_dao.dart';
import 'package:pos_app/core/utils/currency_formatter.dart';
import 'package:pos_app/core/utils/percent.dart';
import 'package:pos_app/features/receipts/domain/receipt_labels.dart';
import 'package:pos_app/features/shifts/domain/shift_summary.dart';

import '../../_support/test_db.dart';

void main() {
  late AppDatabase db;
  late int scId, vatId;

  setUp(() async {
    db = openInMemoryDatabase();
    scId = await db.taxDao
        .upsertRate(TaxRatesCompanion.insert(name: 'Service', rate: 0.10));
    vatId = await db.taxDao.upsertRate(TaxRatesCompanion.insert(
        name: 'VAT', rate: 0.13, isCompound: const Value(true)));
  });
  tearDown(() => db.close());

  final day = DateTime(2026, 6, 10);
  DateTime at(int h, [int d = 0]) =>
      DateTime(day.year, day.month, day.day + d, h);
  final from = DateTime(2026, 6, 10);
  final to = DateTime(2026, 6, 10, 23, 59, 59);

  /// An order with [rows] as its order_taxes snapshot (name, percent,
  /// amount, inclusive).
  Future<int> order(double total, double tax,
      {List<(String, double, double, bool)> rows = const [],
      DateTime? when,
      String status = 'completed'}) async {
    final id = await db.ordersDao.insertOrder(OrdersCompanion.insert(
      stockLinked: const Value(1),
      subtotal: total - tax,
      taxTotal: Value(tax),
      total: total,
      paymentMethod: 'cash',
      status: Value(status),
      createdAt: Value(when ?? at(12)),
    ));
    if (rows.isNotEmpty) {
      await db.ordersDao.insertTaxLines([
        for (final (name, pct, amount, inc) in rows)
          OrderTaxesCompanion.insert(
            orderId: id,
            taxRateId: name == 'VAT' ? vatId : scId,
            taxRateName: name,
            taxRatePercent: pct,
            taxableAmount: 0,
            taxAmount: amount,
            isInclusive: Value(inc),
          ),
      ]);
    }
    return id;
  }

  /// Spec Ex. 2: Service 10 % + VAT 13 % on top, total 1,534.56.
  Future<int> nepal({DateTime? when}) => order(1534.56, 300.00,
      when: when,
      rows: [('Service', 0.10, 123.46, false), ('VAT', 0.13, 176.54, false)]);

  Future<void> refund(int id, double amount, DateTime when) =>
      db.ordersDao.insertReturn(ReturnsCompanion.insert(
          orderId: id, amount: amount, createdAt: Value(when)));

  List<(String, double)> named(List<TaxRateTotalLike> rows) =>
      [for (final r in rows) (r.label, r.amount)];

  group('dashboard', () {
    test('Ex. 6: a partial refund splits 202.25 into 83.23 + 119.02',
        () async {
      final id = await nepal();
      await refund(id, 500, at(13));
      expect(await db.ordersDao.vatCollectedForPeriod(from, to), 202.25);
      final rows = await db.ordersDao.taxByRateForPeriod(from, to);
      expect(named([for (final r in rows) TaxRateTotalLike.of(r)]),
          [('Service 10%', 83.23), ('VAT 13%', 119.02)]);
    });

    test('a voided order is out; the rows still add up', () async {
      await nepal();
      final v = await nepal();
      await db.ordersDao.voidOrder(v, at: at(14));
      final rows = await db.ordersDao.taxByRateForPeriod(from, to);
      expect(named([for (final r in rows) TaxRateTotalLike.of(r)]),
          [('Service 10%', 123.46), ('VAT 13%', 176.54)]);
    });

    test('an imported order with tax but no rows is "Tax (unnamed)"; '
        'the rows sum to the headline', () async {
      await nepal();
      await order(113, 13); // a CSV import: tax_total, no rows
      await order(50, 0); // no tax at all opens no row
      final overall = await db.ordersDao.vatCollectedForPeriod(from, to);
      final rows = await db.ordersDao.taxByRateForPeriod(from, to);
      expect(named([for (final r in rows) TaxRateTotalLike.of(r)]), [
        ('Service 10%', 123.46),
        ('VAT 13%', 176.54),
        ('Tax (unnamed)', 13.00),
      ]);
      expect(rows.fold<int>(0, (s, r) => s + (r.amount * 100).round()),
          (overall * 100).round());
    });

    test('a rate edited from 9 % to 12 % shows twice; same name and '
        'percent merge', () async {
      await order(109, 9, rows: [('GST', 0.09, 9, false)]);
      await order(112, 12, rows: [('GST', 0.12, 12, false)]);
      await order(109, 9, rows: [(' GST', 0.09, 9, false)]);
      final rows = await db.ordersDao.taxByRateForPeriod(from, to);
      expect(named([for (final r in rows) TaxRateTotalLike.of(r)]),
          [('GST 9%', 18.0), ('GST 12%', 12.0)]);
    });

    test('an old single-rate order reports exactly as before', () async {
      final id = await order(113, 13, rows: [('VAT', 0.13, 13, false)]);
      await refund(id, 33.33, at(13));
      final overall = await db.ordersDao.vatCollectedForPeriod(from, to);
      final rows = await db.ordersDao.taxByRateForPeriod(from, to);
      expect(rows, hasLength(1), reason: 'the dashboard lists no rows');
      expect(rows.single.amount, overall);
    });
  });

  group('end of day', () {
    test('Ex. 6: the refund\'s 97.75 tax splits 40.23 + 57.52', () async {
      final id = await nepal();
      await refund(id, 500, at(13));
      final f = await db.shiftsDao.figuresForWindow(at(0), at(0, 1));
      expect(f.grossTax, 300.00);
      expect(f.refundedTax, 97.75);
      expect([for (final r in f.taxByRate) (r.name, r.gross, r.refunded, r.net)],
          [
            ('Service', 123.46, 40.23, 83.23),
            ('VAT', 176.54, 57.52, 119.02),
          ]);
      expect(f.taxByRate.fold<int>(0, (s, r) => s + (r.net * 100).round()),
          (f.netTax * 100).round());
    });

    test('a void of the remainder hands back the rest by the same ratio',
        () async {
      final id = await nepal();
      await refund(id, 500, at(13));
      await db.ordersDao.voidOrder(id, at: at(14));
      final f = await db.shiftsDao.figuresForWindow(at(0), at(0, 1));
      expect(f.netTax, 0);
      expect([for (final r in f.taxByRate) (r.name, r.net)],
          [('Service', 0.0), ('VAT', 0.0)]);
    });

    test('a negative day: a refund of an earlier day\'s sale', () async {
      final id = await nepal(when: at(12, -1));
      await order(113, 13, rows: [('VAT', 0.13, 13, false)]);
      await refund(id, 500, at(13));
      final f = await db.shiftsDao.figuresForWindow(at(0), at(0, 1));
      expect(f.grossTax, 13);
      expect(f.refundedTax, 97.75);
      expect(f.netTax, -84.75);
      final rows = f.taxByRate;
      expect([for (final r in rows) (r.name, r.gross, r.refunded)], [
        ('Service', 0.0, 40.23),
        ('VAT', 13.0, 57.52),
      ]);
      expect(rows.fold<int>(0, (s, r) => s + (r.net * 100).round()),
          (f.netTax * 100).round());
    });

    test('the frozen summary prints one (net) row per rate', () async {
      final id = await nepal();
      await refund(id, 500, at(13));
      final text = buildShiftSummary(
        ShiftClose(
            shiftId: 1,
            openingCash: 0,
            paidOut: 0,
            countedCash: 0,
            figures:
                await db.shiftsDao.figuresForWindow(at(0), at(0, 1))),
        shopName: 'Shop',
        taxName: 'VAT',
        fmt: CurrencyFormatter(symbol: r'$ ', locale: 'en_US'),
      );
      final lines = text.split('\n');
      final i = lines.indexWhere((l) => l.startsWith('Tax (net)'));
      expect(i, greaterThan(0), reason: text);
      expect(lines[i + 1], startsWith('Service 10% (net)'));
      expect(lines[i + 1], endsWith('83.23'));
      expect(lines[i + 2], startsWith('VAT 13% (net)'));
      expect(lines[i + 2], endsWith('119.02'));
    });

    test('a single-rate day prints exactly as before', () async {
      await order(113, 13, rows: [('VAT', 0.13, 13, false)]);
      final f = await db.shiftsDao.figuresForWindow(at(0), at(0, 1));
      final text = buildShiftSummary(
        ShiftClose(
            shiftId: 1, openingCash: 0, paidOut: 0, countedCash: 0, figures: f),
        shopName: 'Shop',
        taxName: 'VAT',
        fmt: CurrencyFormatter(symbol: r'$ ', locale: 'en_US'),
      );
      final legacy = buildShiftSummary(
        ShiftClose(
            shiftId: 1,
            openingCash: 0,
            paidOut: 0,
            countedCash: 0,
            figures: ShiftFigures(
                from: f.from,
                to: f.to,
                sales: f.sales,
                refunds: f.refunds,
                voids: f.voids)),
        shopName: 'Shop',
        taxName: 'VAT',
        fmt: CurrencyFormatter(symbol: r'$ ', locale: 'en_US'),
      );
      expect(text, legacy);
      expect(text, contains('VAT (net)'));
    });
  });

  test('receipts list the tax rows by name and percent, in written order',
      () async {
    final id = await order(1456.72, 222.22, rows: [
      ('SGST', 0.09, 111.11, false),
      ('CGST', 0.09, 111.11, false),
    ]);
    final rows = await db.ordersDao.getTaxBreakdown(id);
    expect([for (final t in rows) taxLineLabel(t)],
        ['SGST (9%)', 'CGST (9%)']);
  });
}

/// A dashboard row as the dashboard labels it.
class TaxRateTotalLike {
  TaxRateTotalLike(this.label, this.amount);
  factory TaxRateTotalLike.of(TaxRateTotal r) => TaxRateTotalLike(
      r.isUnnamed
          ? 'Tax (unnamed)'
          : '${r.name} ${formatRatePercent(r.percent)}'
              '${r.isInclusive ? ' incl.' : ''}',
      r.amount);
  final String label;
  final double amount;
}
