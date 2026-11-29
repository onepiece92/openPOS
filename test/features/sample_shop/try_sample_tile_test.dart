import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'package:pos_app/core/database/app_database.dart';
import 'package:pos_app/core/providers/database_provider.dart';
import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/features/onboarding/domain/locale_country.dart';
import 'package:pos_app/features/sample_shop/data/sample_shop_loader.dart';
import 'package:pos_app/features/sample_shop/presentation/setup_choice.dart';
import 'package:pos_app/features/sample_shop/presentation/try_sample_shop_tile.dart';
import 'package:pos_app/features/settings/data/factory_reset.dart';

import '../../_support/sales.dart';
import '../../_support/temp_hive.dart';
import '../../_support/test_db.dart';

/// "Try a sample shop" in Settings, after setup: never over data.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Box<dynamic> box;
  late AppDatabase db;
  late ProviderContainer c;

  setUp(() async {
    box = await openTempSettingsBox(more: ['held_orders']);
    db = openInMemoryDatabase();
    addTearDown(db.close);
    // A shop that was set up (here: name and currency of its own).
    await box.put(kOnboardingCompleteKey, true);
    await box.put(kCurrencyCode, 'GBP');
    await box.put(kCurrencySymbol, '£');
  });

  Future<GoRouter> pump(WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(900, 1800);
    addTearDown(tester.view.reset);
    c = ProviderContainer(overrides: [
      settingsBoxProvider.overrideWithValue(box),
      databaseProvider.overrideWithValue(db),
      deviceRegionProvider.overrideWithValue('DE'),
    ]);
    addTearDown(c.dispose);
    final router = GoRouter(initialLocation: '/settings', routes: [
      GoRoute(
          path: '/settings',
          builder: (_, __) => const Scaffold(body: TrySampleShopTile())),
      GoRoute(path: '/pos', builder: (_, __) => const Text('POS home')),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
        container: c, child: MaterialApp.router(routerConfig: router)));
    await tester.pumpAndSettle();
    return router;
  }

  String path(GoRouter r) => r.routerDelegate.currentConfiguration.uri.path;

  Future<void> tapTile(WidgetTester tester) async {
    await tester.runAsync(() async {
      await tester.tap(find.byKey(const ValueKey('try-sample-shop')));
      for (var i = 0;
          i < 100 && find.byType(AlertDialog).evaluate().isEmpty;
          i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump();
      }
    });
    await tester.pumpAndSettle();
  }

  testWidgets('hidden while the shop is the sample shop', (tester) async {
    await box.put(kSampleShopKey, 'US');
    await pump(tester);
    expect(find.text(kTrySampleShop), findsNothing);
  });

  testWidgets(
      'an empty shop: asked once, then the picker loads the sample over '
      'its settings', (tester) async {
    final router = await pump(tester);
    await tapTile(tester);
    expect(find.text(kTrySampleConfirmTitle), findsOneWidget);
    expect(find.text(kTrySampleConfirmBody), findsOneWidget);

    // Cancel: nothing changes.
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text(kSamplePickerTitle), findsNothing);
    expect(box.get(kSampleShopKey), isNull);

    await tapTile(tester);
    await tester.runAsync(() async {
      await tester.tap(find.widgetWithText(FilledButton, kOpenSampleShop));
      for (var i = 0;
          i < 100 && find.text(kSamplePickerTitle).evaluate().isEmpty;
          i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump();
      }
    });
    await tester.pumpAndSettle();
    expect(find.text(kSamplePickerTitle), findsOneWidget);
    // The device region's country is pre-selected.
    expect(
        tester
            .widget<ListTile>(find.byKey(const ValueKey('sample-country-DE')))
            .selected,
        isTrue);
    await tester.runAsync(() async {
      await tester.tap(find.widgetWithText(FilledButton, kOpenSampleShop));
      for (var i = 0; i < 300 && path(router) != '/pos'; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump();
      }
    });
    await tester.pumpAndSettle();
    expect(path(router), '/pos');
    expect(find.text(kSamplePickerTitle), findsNothing);
    final s = c.read(settingsProvider);
    expect(s.sampleShop, 'DE');
    expect((s.currencyCode, s.currencySymbol), ('EUR', '€'));
    expect(await tester.runAsync(() => db.select(db.orders).get()),
        hasLength(kSampleOrderCount));
  });

  for (final held in [false, true]) {
    testWidgets(
        'a shop with ${held ? 'only a held ticket' : 'data'}: never loaded '
        'over; leads only into the Factory Reset confirms', (tester) async {
      if (held) {
        await Hive.box<dynamic>('held_orders').put('t1', '{}');
      } else {
        await tester.runAsync(() => seedProduct(db, sku: 'MINE'));
      }
      await pump(tester);
      await tapTile(tester);
      expect(find.text(kTrySampleHasDataTitle), findsOneWidget);
      expect(find.text(kTrySampleConfirmTitle), findsNothing);

      // Cancel: nothing.
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);

      // Factory Reset…: the reset's own confirm; cancelling it changes
      // nothing either.
      await tapTile(tester);
      await tester.runAsync(() async {
        await tester.tap(find.text(kTrySampleGoToReset));
        for (var i = 0;
            i < 100 && find.text(kFactoryResetTitle).evaluate().isEmpty;
            i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          await tester.pump();
        }
      });
      await tester.pumpAndSettle();
      expect(find.text(kFactoryResetTitle), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      expect(find.text(kSamplePickerTitle), findsNothing);
      expect(box.get(kSampleShopKey), isNull);
      expect(isFactoryResetPending(box), isFalse);
      expect(c.read(settingsProvider).currencyCode, 'GBP');
      if (!held) {
        expect(await tester.runAsync(() => db.select(db.products).get()),
            hasLength(1));
      }
    });
  }
}
