import 'dart:io';

import 'package:csv/csv.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';

import 'package:pos_app/core/database/app_database.dart';
import 'package:pos_app/features/backup/data/backup_repository.dart';
import 'package:pos_app/features/orders/domain/order_number.dart';
import 'package:pos_app/core/utils/currency_formatter.dart';
import 'package:pos_app/features/receipts/domain/receipt_text.dart';
import 'package:pos_app/features/receipts/presentation/receipt_body.dart';

import '../../_support/test_db.dart';

/// The orders / sales-report CSV exports are written a page at a time with
/// the product SKU joined in SQL. Files already in users' hands must stay
/// re-importable, so the output has to be byte-for-byte what the previous
/// implementation (kept below, verbatim, as the reference) produced.
void main() {
  late AppDatabase db;
  late Directory tmp;

  setUp(() async {
    db = openInMemoryDatabase();
    tmp = await Directory.systemTemp.createTemp('pos_csv_');
  });
  tearDown(() async {
    await db.close();
    await tmp.delete(recursive: true);
  });

  // ── The implementation this replaced ─────────────────────────────────────

  Future<List<QueryRow>> legacyAllOrdersWithItems() => db.customSelect(
        'SELECT '
        'o.id as o_id, o.status, o.subtotal as o_subtotal, o.tax_total, o.discount_total as o_discount, o.total as o_total, o.tip_amount as o_tip, '
        'o.payment_method, o.tendered_amount, o.change_amount, o.customer_id, o.notes, o.created_at, '
        'oi.id as item_id, oi.product_id, oi.product_name, oi.unit_price, oi.quantity, oi.discount as item_discount, '
        'oi.tax_amount as item_tax, oi.line_total, '
        'c.name as customer_name '
        'FROM orders o '
        'LEFT JOIN order_items oi ON o.id = oi.order_id '
        'LEFT JOIN customers c ON o.customer_id = c.id '
        'ORDER BY o.created_at DESC',
      ).get();

  Future<String> legacyOrdersCsv() async {
    final data = await legacyAllOrdersWithItems();
    final List<List<dynamic>> rows = [
      [
        'Order ID', 'Status', 'Subtotal', 'Tax Total', 'Discount', 'Total', //
        'Tip', 'Payment Method', 'Tendered', 'Change', 'Customer Name', 'Notes',
        'Created At', 'Item Product ID', 'Item Name', 'Item SKU',
        'Item Price', 'Item Qty', 'Item Discount', 'Item Tax', 'Item Total',
        // 1.3.0 appends the per-rate tax column; nothing before it moves.
        'Tax Breakdown',
      ],
    ];
    for (final row in data) {
      String sku = '';
      final productId = row.read<int?>('product_id');
      if (productId != null) {
        final p = await (db.select(db.products)
              ..where((p) => p.id.equals(productId)))
            .getSingleOrNull();
        sku = p?.sku ?? '';
      }
      rows.add([
        row.read<int>('o_id'),
        row.read<String>('status'),
        row.read<double>('o_subtotal'),
        row.read<double>('tax_total'),
        row.read<double>('o_discount'),
        row.read<double>('o_total'),
        row.read<double>('o_tip'),
        row.read<String>('payment_method'),
        row.read<double?>('tendered_amount') ?? 0.0,
        row.read<double?>('change_amount') ?? 0.0,
        row.read<String?>('customer_name') ?? '',
        row.read<String?>('notes') ?? '',
        row.read<DateTime>('created_at').toIso8601String(),
        productId ?? '',
        row.read<String?>('product_name') ?? '',
        sku,
        row.read<double?>('unit_price') ?? 0.0,
        row.read<int?>('quantity') ?? 0,
        row.read<double?>('item_discount') ?? 0.0,
        row.read<double?>('item_tax') ?? 0.0,
        row.read<double?>('line_total') ?? 0.0,
        '', // the fixture's orders carry no tax rows
      ]);
    }
    return const ListToCsvConverter().convert(rows);
  }

  Future<String> legacySalesReportCsv() async {
    final data = await legacyAllOrdersWithItems();
    final List<List<dynamic>> rows = [
      [
        'Date', 'Order ID', 'Item', 'Qty', 'Unit Price', 'Line Total', //
        'Payment', 'Customer', 'Status'
      ],
    ];
    for (final row in data) {
      rows.add([
        row.read<DateTime>('created_at').toIso8601String().split('T')[0],
        row.read<int>('o_id'),
        row.read<String?>('product_name') ?? 'Unknown',
        row.read<int?>('quantity') ?? 0,
        row.read<double?>('unit_price') ?? 0.0,
        row.read<double?>('line_total') ?? 0.0,
        row.read<String>('payment_method'),
        row.read<String?>('customer_name') ?? 'Walk-in',
        row.read<String>('status'),
      ]);
    }
    return const ListToCsvConverter().convert(rows);
  }

  // ── Fixture ──────────────────────────────────────────────────────────────

  /// A small shop exercising every column: quoting (commas, quotes, line
  /// breaks), NULLs, a customer, a secondary-unit line, an order without
  /// lines, a renamed product, voided/refunded statuses, and two orders
  /// sharing a timestamp.
  Future<void> seed() async {
    final tea = await db.productsDao.upsert(ProductsCompanion.insert(
        sku: 'TEA-01', name: 'Tea (renamed since)', price: 100));
    final eggs = await db.productsDao.upsert(
        ProductsCompanion.insert(sku: 'EGG,"XL"', name: 'Eggs', price: 15));
    final asha = await db.customersDao
        .upsert(CustomersCompanion.insert(name: 'Asha "AG" Gurung, Mrs'));

    Future<int> order(
      DateTime at, {
      String status = 'completed',
      double subtotal = 100,
      double tax = 0,
      double discount = 0,
      String method = 'cash',
      double? tendered,
      double? change,
      int? customerId,
      String? notes,
    }) =>
        db.ordersDao.insertOrder(OrdersCompanion.insert(
          subtotal: subtotal,
          total: subtotal + tax - discount,
          paymentMethod: method,
          status: Value(status),
          taxTotal: Value(tax),
          discountTotal: Value(discount),
          tenderedAmount: Value(tendered),
          changeAmount: Value(change),
          customerId: Value(customerId),
          notes: Value(notes),
          createdAt: Value(at),
        ));
    OrderItemsCompanion item(int o, int product, String name, double price,
            int qty,
            {double discount = 0, double tax = 0}) =>
        OrderItemsCompanion.insert(
          orderId: o,
          productId: product,
          productName: name,
          unitPrice: price,
          quantity: qty,
          discount: Value(discount),
          taxAmount: Value(tax),
          lineTotal: price * qty - discount,
        );

    final o1 = await order(DateTime(2026, 3, 1, 9, 30),
        subtotal: 280.5,
        tax: 36.47,
        discount: 10,
        tendered: 500,
        change: 193.03,
        customerId: asha,
        notes: 'Ring bell, then wait\nSecond line; says "hi"');
    final o2 = await order(DateTime(2026, 3, 2, 18, 5, 7),
        status: 'voided', method: 'card');
    await order(DateTime(2026, 3, 3, 8), subtotal: 0); // no lines at all
    final o4 = await order(DateTime(2026, 3, 2, 18, 5, 7), // same second as o2
        status: 'refunded',
        method: 'wallet',
        customerId: asha);
    final o5 = await order(DateTime(2025, 12, 31, 23, 59, 59), subtotal: 45);
    await db.ordersDao.insertItems([
      item(o1, tea, 'Tea', 100, 2, tax: 26),
      item(o1, eggs, 'Eggs (dozen)', 90.5, 1, discount: 10, tax: 10.47),
      item(o2, tea, 'Tea', 100, 1),
      item(o4, eggs, 'Eggs', 15, 4),
      item(o4, tea, 'Tea, "special"', 40, 1),
      item(o5, eggs, 'Eggs', 15, 3),
    ]);
  }

  Future<String> written(Future<void> Function(File file) write) async {
    final file = File('${tmp.path}/out.csv');
    await write(file);
    // Compare bytes, not decoded text, so encoding and line endings count.
    return String.fromCharCodes(await file.readAsBytes());
  }

  String bytesOf(String s) => String.fromCharCodes(s.codeUnits);

  test('orders CSV is byte-identical to the previous implementation, '
      'whatever the page size', () async {
    await seed();
    final expected = await legacyOrdersCsv();
    expect(expected, contains('TEA-01'));
    expect(expected.split('\r\n'), hasLength(8), reason: 'header + 7 rows');

    final repo = BackupRepository(db);
    for (final pageSize in [1, 2, 3, 500]) {
      expect(
        await written((f) => repo.writeOrdersCsv(f, pageSize: pageSize)),
        bytesOf(expected),
        reason: 'pageSize $pageSize',
      );
    }
    expect(await written(repo.writeOrdersCsv), bytesOf(expected));
  });

  /// [csv] cut into records: at each row separator outside a quoted cell.
  List<String> records(String csv) {
    final out = <String>[];
    var start = 0;
    var quoted = false;
    for (var i = 0; i < csv.length; i++) {
      if (csv[i] == '"') quoted = !quoted;
      if (!quoted && csv.startsWith('\r\n', i)) {
        out.add(csv.substring(start, i));
        start = i + 2;
      }
    }
    return out..add(csv.substring(start));
  }

  /// What the sales report must be now: every record of the previous
  /// implementation's nine-column file, untouched, with one cell after it.
  /// The fixture's orders have no invoice number, so their receipts print
  /// `#<order id>`; the id is read from the old file's own second cell
  /// (the first, a date, holds no comma).
  String withBillNo(String legacy) {
    final old = records(legacy);
    return [
      '${old.first},Bill No',
      // Independent of the production helper: ="#<id>", CSV-quoted.
      for (final r in old.skip(1)) '$r,"=""#${r.split(',')[1]}"""',
    ].join('\r\n');
  }

  test(
      'sales report CSV: the nine old columns are byte-identical to the '
      'previous implementation, and Bill No follows them', () async {
    await seed();
    final legacy = await legacySalesReportCsv();
    expect(legacy, contains('"Tea, ""special"""'),
        reason: 'the reference holds a quoted cell');
    expect(records(legacy), hasLength(8), reason: 'header + 7 rows');
    final expected = withBillNo(legacy);
    final repo = BackupRepository(db);
    for (final pageSize in [1, 2, 500]) {
      expect(
        await written((f) => repo.writeSalesReportCsv(f, pageSize: pageSize)),
        bytesOf(expected),
        reason: 'pageSize $pageSize',
      );
    }
  });

  group('sales report "Bill No"', () {
    /// One order with one line of Tea (2 × 100), placed on 1 March 2026.
    Future<Order> sale({
      int? invoiceNo,
      String prefix = '',
      String status = 'completed',
      int hour = 9,
      String item = 'Tea',
      int? customerId,
    }) async {
      final id = await db.ordersDao.insertOrder(OrdersCompanion.insert(
        subtotal: 200,
        total: 200,
        paymentMethod: 'cash',
        status: Value(status),
        invoiceNo: Value(invoiceNo),
        invoicePrefix: Value(prefix),
        customerId: Value(customerId),
        createdAt: Value(DateTime(2026, 3, 1, hour)),
      ));
      await db.ordersDao.insertItems([
        OrderItemsCompanion.insert(
          orderId: id,
          productId: 1,
          productName: item,
          unitPrice: 100,
          quantity: 2,
          lineTotal: 200,
        ),
      ]);
      return (await db.ordersDao.getById(id))!;
    }

    Future<List<String>> lines() async =>
        (await written(BackupRepository(db).writeSalesReportCsv))
            .split('\r\n');

    setUp(() => db.productsDao.upsert(
        ProductsCompanion.insert(sku: 'TEA-01', name: 'Tea', price: 100)));

    test('the header is the nine old columns, then Bill No', () async {
      expect(
          (await lines()).single,
          'Date,Order ID,Item,Qty,Unit Price,Line Total,Payment,Customer,'
          'Status,Bill No');
    });

    test('a normal sale carries the bill number its receipt prints, last',
        () async {
      // Order id 1, bill #17: the two numbers differ, as in a real shop.
      final order = await sale(invoiceNo: 17);
      expect(order.id, 1);
      expect(order.billNo, '#17');

      final out = await lines();
      expect(out, hasLength(2));
      expect(out[1],
          '2026-03-01,1,Tea,2,100.0,200.0,cash,Walk-in,completed,"=""#17"""');
      final header = out[0].split(',');
      final cells = out[1].split(',');
      expect(header.last, 'Bill No');
      expect(cells, hasLength(header.length));
      expect(cells.last, '"=""${order.billNo}"""');
      expect(cells[header.indexOf('Order ID')], '${order.id}');
      // The receipt's own line, built by the receipt code.
      final receipt = buildReceiptText(
        ReceiptBodyData(
          order: order,
          items: await db.ordersDao.getItems(order.id),
          taxes: const [],
          businessName: 'Shop',
        ),
        CurrencyFormatter(symbol: r'$', locale: 'en_US'),
      );
      expect(receipt.split('\n')[1], startsWith('Bill ${order.billNo} · '));
    });

    test('a prefixed bill keeps its prefix; every line of an order repeats it',
        () async {
      final order = await sale(invoiceNo: 4, prefix: '2082/83');
      await db.ordersDao.insertItems([
        OrderItemsCompanion.insert(
          orderId: order.id,
          productId: 1,
          productName: 'Bun',
          unitPrice: 30,
          quantity: 1,
          lineTotal: 30,
        ),
      ]);
      final out = await lines();
      expect(out.sublist(1), [
        '2026-03-01,1,Tea,2,100.0,200.0,cash,Walk-in,completed,'
            '"=""2082/83-4"""',
        '2026-03-01,1,Bun,1,30.0,30.0,cash,Walk-in,completed,'
            '"=""2082/83-4"""',
      ]);
    });

    test(
        'an item and a customer with a comma, quotes and a line break: the '
        'nine old columns are written as they always were, Bill No after',
        () async {
      final customer = await db.customersDao.upsert(
          CustomersCompanion.insert(name: 'Asha "AG" Gurung,\nMrs'));
      await sale(
          invoiceNo: 17, item: 'Tea, "special"\nlarge', customerId: customer);
      final raw = await written(BackupRepository(db).writeSalesReportCsv);
      final record = records(raw)[1];

      // The nine columns, as 1.2.0 wrote this row: a literal, not derived.
      const nine = '2026-03-01,1,"Tea, ""special""\nlarge",2,100.0,200.0,'
          'cash,"Asha ""AG"" Gurung,\nMrs",completed';
      expect(record, startsWith('$nine,'));
      // Bill No on its own: exactly what follows the ninth column.
      expect(record.substring(nine.length + 1), '"=""#17"""');

      final parsed =
          const CsvToListConverter(shouldParseNumbers: false).convert(raw);
      expect(parsed, hasLength(2), reason: 'one header, one row');
      expect(parsed[0].sublist(0, 9), [
        'Date', 'Order ID', 'Item', 'Qty', 'Unit Price', 'Line Total', //
        'Payment', 'Customer', 'Status'
      ]);
      expect(parsed[0].sublist(9), ['Bill No']);
      expect(parsed[1], hasLength(10));
      expect(parsed[1][2], 'Tea, "special"\nlarge');
      expect(parsed[1][7], 'Asha "AG" Gurung,\nMrs');
      expect(parsed[1][9], '="#17"');
    });

    test('a prefix with a comma, quotes or a line break stays one cell',
        () async {
      final order = await sale(invoiceNo: 3, prefix: 'FY "25", A\nB');
      final raw = await written(BackupRepository(db).writeSalesReportCsv);
      expect(raw, endsWith(',completed,"=""FY """"25"""", A\nB-3"""'));
      final parsed =
          const CsvToListConverter(shouldParseNumbers: false).convert(raw);
      expect(parsed, hasLength(2));
      expect(parsed[1], hasLength(parsed[0].length));
      expect(parsed[1].last, '="${order.billNo.replaceAll('"', '""')}"');
    });

    test(
        'a held row has no bill number: empty cell. A sale from before '
        'invoice numbers shows its row id, as its receipt does', () async {
      final held = await sale(status: 'held', hour: 10);
      final legacy = await sale(hour: 9);
      expect(held.invoiceNo, isNull);
      expect(legacy.billNo, '#${legacy.id}');
      final out = await lines();
      expect(out.sublist(1), [
        '2026-03-01,${held.id},Tea,2,100.0,200.0,cash,Walk-in,held,',
        '2026-03-01,${legacy.id},Tea,2,100.0,200.0,cash,Walk-in,completed,'
            '"=""#${legacy.id}"""',
      ]);
    });

    test('exact CSV text of the Bill No cell for each kind of bill number',
        () async {
      final cases = <(String, int, String)>[
        ('12', 5, '"=""12-5"""'), // plain prefix
        ('0012', 7, '"=""0012-7"""'), // leading zeros kept
        ('', 17, '"=""#17"""'), // no prefix
        ('A"B', 2, '"=""A""""B-2"""'), // a double quote
        ('A,B', 3, '"=""A,B-3"""'), // a comma
        ('=SUM(1)', 1, '"=""=SUM(1)-1"""'), // formula-looking prefixes
        ('+x', 4, '"=""+x-4"""'),
        ('-x', 6, '"=""-x-6"""'),
        ('@x', 8, '"=""@x-8"""'),
        ('A\nB', 9, '"=""A\nB-9"""'), // a line break
      ];
      for (final c in cases) {
        await sale(prefix: c.$1, invoiceNo: c.$2);
      }
      final out = await lines();
      expect(out, hasLength(cases.length + 1));
      final got = out.sublist(1).map((l) => l.split(',completed,').last);
      expect(got.toSet(), cases.map((c) => c.$3).toSet());
      // An empty bill no is an empty cell, not ="".
      expect(BackupRepository.spreadsheetText(''), '');
    });
  });

  test('an empty history exports just the header, as before', () async {
    final repo = BackupRepository(db);
    expect(await written(repo.writeOrdersCsv), await legacyOrdersCsv());
    final legacy = await legacySalesReportCsv();
    expect(legacy,
        'Date,Order ID,Item,Qty,Unit Price,Line Total,Payment,Customer,Status');
    expect(await written(repo.writeSalesReportCsv), '$legacy,Bill No');
  });

  test('the export still round-trips through importOrders', () async {
    await seed();
    final repo = BackupRepository(db);
    final csv = await written(repo.writeOrdersCsv);

    // A second, empty shop to import into (separate in-memory databases).
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    addTearDown(
        () => driftRuntimeOptions.dontWarnAboutMultipleDatabases = false);
    final other = openInMemoryDatabase();
    addTearDown(other.close);
    final imported = await BackupRepository(other).importOrders(csv);
    expect(imported, greaterThan(0));
    final count = await other
        .customSelect('SELECT COUNT(*) AS c FROM orders')
        .map((r) => r.read<int>('c'))
        .getSingle();
    expect(count, imported);
  });

  test('each page is one bounded query — no lookup per row', () async {
    await seed();
    final rows = await db.ordersDao.ordersWithItemsPage(limit: 2);
    // Newest two orders: the line-less one, then the later-inserted of the
    // two sharing a timestamp (2 lines).
    expect(rows.map((r) => r.read<int>('o_id')), [3, 4, 4]);
    expect(rows.map((r) => r.read<String?>('product_sku')),
        [null, 'EGG,"XL"', 'TEA-01']);
  });

  test('Tax Breakdown lists each tax row by name and percent, in order, on '
      'every row of the order', () async {
    final rate = await db.taxDao.upsertRate(
        TaxRatesCompanion.insert(name: 'CGST', rate: 0.09));
    final product = await db.productsDao.upsert(
        ProductsCompanion.insert(sku: 'X', name: 'X', price: 1));
    final o = await db.ordersDao.insertOrder(OrdersCompanion.insert(
        subtotal: 1234.5,
        taxTotal: const Value(222.22),
        total: 1456.72,
        paymentMethod: 'cash'));
    await db.ordersDao.insertItems([
      for (final n in ['A', 'B'])
        OrderItemsCompanion.insert(
            orderId: o,
            productId: product,
            productName: n,
            unitPrice: 1,
            quantity: 1,
            lineTotal: 1),
    ]);
    await db.ordersDao.insertTaxLines([
      for (final (name, amount) in [('CGST', 111.11), (' SGST ', 111.11)])
        OrderTaxesCompanion.insert(
            orderId: o,
            taxRateId: rate,
            taxRateName: name,
            taxRatePercent: 0.09,
            taxableAmount: 1234.5,
            taxAmount: amount),
    ]);
    await written(BackupRepository(db).writeOrdersCsv);
    final rows = const CsvToListConverter(shouldParseNumbers: false)
        .convert(await File('${tmp.path}/out.csv').readAsString());
    expect(rows.first.last, 'Tax Breakdown');
    expect(rows.first[20], 'Item Total', reason: 'columns keep their place');
    expect([for (final r in rows.skip(1)) r.last],
        ['CGST 9%=111.11; SGST 9%=111.11', 'CGST 9%=111.11; SGST 9%=111.11']);
  });
}
