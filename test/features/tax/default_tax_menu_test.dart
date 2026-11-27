import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'package:pos_app/core/database/app_database.dart';
import 'package:pos_app/core/providers/database_provider.dart';
import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/features/cart/presentation/providers/cart_notifier.dart';
import 'package:pos_app/features/tax/presentation/tax_settings_screen.dart';

import '../../_support/temp_hive.dart';
import '../../_support/test_db.dart';

void main() {
  late AppDatabase db;
  late Box<dynamic> box;
  setUp(() async {
    db = openInMemoryDatabase();
    box = await openTempSettingsBox();
  });
  tearDown(() => db.close());

  testWidgets('a default tax can be set, then removed; new carts start bare',
      (tester) async {
    final id = await db.taxDao.upsertRate(TaxRatesCompanion.insert(
        name: 'VAT', rate: 0.1, inclusionType: const Value('exclusive')));
    final c = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(db),
      settingsBoxProvider.overrideWithValue(box),
    ]);
    addTearDown(c.dispose);
    final router = GoRouter(
        routes: [GoRoute(path: '/', builder: (_, __) => const TaxSettingsScreen())]);
    addTearDown(router.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
        container: c, child: MaterialApp.router(routerConfig: router)));
    await tester.pumpAndSettle();

    await tester.tap(find.byType(PopupMenuButton<String>));
    await tester.pumpAndSettle();
    expect(find.text('Remove default'), findsNothing);
    await tester.tap(find.text('Set as default'));
    await tester.pumpAndSettle();
    expect(c.read(defaultTaxIdProvider), id);
    expect(c.read(selectedTaxRatesProvider), [id]);

    await tester.tap(find.byType(PopupMenuButton<String>));
    await tester.pumpAndSettle();
    expect(find.text('Set as default'), findsNothing);
    await tester.tap(find.text('Remove default'));
    await tester.pumpAndSettle();
    expect(c.read(defaultTaxIdProvider), isNull);
    c.read(selectedTaxRatesProvider.notifier).reset();
    expect(c.read(selectedTaxRatesProvider), isEmpty);
  });
}
