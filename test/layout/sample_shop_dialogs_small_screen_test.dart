import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'package:pos_app/core/database/app_database.dart';
import 'package:pos_app/core/providers/database_provider.dart';
import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/core/theme/app_theme.dart';
import 'package:pos_app/features/cart/data/ticket_sequence.dart'
    show heldOrdersBoxProvider;
import 'package:pos_app/features/sample_shop/presentation/try_sample_shop_tile.dart';

import '../_support/sales.dart';
import '../_support/temp_hive.dart';
import '../_support/test_db.dart';
import 'layout_support.dart';

/// "Try a sample shop" on a 320 px phone with 2x text: both of its dialogs
/// show their whole body text, scrolled to if need be.
void main() {
  late AppDatabase db;

  setUp(() {
    db = openInMemoryDatabase();
    addTearDown(db.close);
  });

  Future<void> openDialog(WidgetTester tester, {required bool hasData}) async {
    final settings =
        await tester.runAsync(() => openTempSettingsBox(more: ['held_orders']));
    if (hasData) await tester.runAsync(() => seedProduct(db, sku: 'A'));
    useScreen(tester);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        databaseProvider.overrideWithValue(db),
        settingsBoxProvider.overrideWithValue(settings!),
        heldOrdersBoxProvider
            .overrideWithValue(Hive.box<dynamic>('held_orders')),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        home: const Scaffold(body: TrySampleShopTile()),
      ),
    ));
    await tester.tap(find.byKey(const ValueKey('try-sample-shop')));
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pumpAndSettle();
  }

  for (final (hasData, body) in [
    (true, kTrySampleHasDataBody),
    (false, kTrySampleConfirmBody),
  ]) {
    testWidgets(
        'shop ${hasData ? 'with' : 'without'} data: dialog text is whole',
        (tester) async {
      await withLayoutErrors((errors) async {
        await openDialog(tester, hasData: hasData);
        final text = find.text(body);
        expect(text, findsOneWidget);
        expect(errors, isEmpty);
        expect(clippedText(tester, within: find.byType(Dialog)), isEmpty);
        // The end of the text can be scrolled into view.
        final r = tester.getRect(text);
        await tester.drag(dialogScrollable(), Offset(0, -r.height),
            warnIfMissed: false);
        await tester.pumpAndSettle();
        expect(tester.getRect(text).bottom,
            lessThanOrEqualTo(tester.getRect(dialogScrollable()).bottom + 0.5));
      });
    });
  }
}
