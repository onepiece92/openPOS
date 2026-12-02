import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pos_app/core/database/app_database.dart';
import 'package:pos_app/core/providers/database_provider.dart';
import 'package:pos_app/features/customers/presentation/widgets/customer_form.dart';

import '../../_support/test_db.dart';

/// A customer's default discount is stored at 2 decimals and pre-filled as
/// stored, so opening the form and saving never changes it.
void main() {
  late AppDatabase db;
  setUp(() => db = openInMemoryDatabase());
  tearDown(() => db.close());

  Future<Customer> load(WidgetTester tester, int id) async =>
      (await tester.runAsync(() => (db.select(db.customers)
            ..where((c) => c.id.equals(id)))
          .getSingle()))!;

  /// Opens the form for [customer] over a page, as the app does.
  Future<void> open(WidgetTester tester, Customer customer) async {
    await tester.pumpWidget(ProviderScope(
      overrides: [databaseProvider.overrideWithValue(db)],
      child: MaterialApp(
        home: Builder(
          builder: (ctx) => TextButton(
            onPressed: () => Navigator.of(ctx).push(MaterialPageRoute<void>(
                builder: (_) =>
                    Scaffold(body: CustomerForm(customer: customer)))),
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  String discountText(WidgetTester tester) => tester
      .widget<EditableText>(find.descendant(
          of: find.widgetWithText(TextFormField, 'Discount percentage'),
          matching: find.byType(EditableText)))
      .controller
      .text;

  Future<void> save(WidgetTester tester) async {
    await tester.ensureVisible(find.text('Save Changes'));
    await tester.tap(find.text('Save Changes'));
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pumpAndSettle();
  }

  testWidgets('12.25% survives a reopen and save', (tester) async {
    final id = (await tester.runAsync(() => db.customersDao.upsert(
        CustomersCompanion.insert(
            name: 'Asha',
            defaultDiscount: const Value(12.25),
            defaultDiscountIsPercent: const Value(true)))))!;

    await open(tester, await load(tester, id));
    expect(discountText(tester), '12.25');
    await save(tester);
    expect((await load(tester, id)).defaultDiscount, 12.25);

    await open(tester, await load(tester, id));
    expect(discountText(tester), '12.25');
  });

  testWidgets('a typed discount is cut to 2 decimals and stored as shown',
      (tester) async {
    final id = (await tester.runAsync(() => db.customersDao.upsert(
        CustomersCompanion.insert(
            name: 'Asha',
            defaultDiscount: const Value(5),
            defaultDiscountIsPercent: const Value(true)))))!;

    await open(tester, await load(tester, id));
    await tester.enterText(
        find.widgetWithText(TextFormField, 'Discount percentage'), '12.345');
    expect(discountText(tester), '12.34');
    await save(tester);
    expect((await load(tester, id)).defaultDiscount, 12.34);
  });
}
