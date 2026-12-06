import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'package:pos_app/app.dart' show POSApp;
import 'package:pos_app/core/database/app_database.dart';
import 'package:pos_app/core/providers/database_provider.dart';
import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/features/cart/data/ticket_sequence.dart'
    show heldOrdersBoxProvider;
import 'package:pos_app/features/guides/presentation/guide_target.dart';
import 'package:pos_app/features/onboarding/data/country_repository.dart';
import 'package:pos_app/features/sample_shop/data/sample_shop_data.dart';
import 'package:pos_app/features/sample_shop/data/sample_shop_loader.dart';

import '../../_support/temp_hive.dart';
import '../../_support/test_db.dart';
import '../../layout/layout_support.dart';

/// The whole app (POSApp) on an in-memory database and settings box, for
/// the guide tests.
class GuideApp {
  late Box<dynamic> settings;
  late AppDatabase db;

  Future<void> setUp() async {
    settings = await openTempSettingsBox(more: ['held_orders']);
    db = openInMemoryDatabase();
    addTearDown(db.close);
  }

  /// Lets Drift's streams and the router catch up.
  Future<void> settle(WidgetTester tester, [int rounds = 10]) async {
    for (var i = 0; i < rounds; i++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  /// Pumps the app. [reducedMotion]: the system asks for no animation (the
  /// default here, so screens can settle). [before]: runs on the container
  /// before the first frame (a cart already in progress, say).
  Future<ProviderContainer> pump(
    WidgetTester tester, {
    Size size = kNormalScreen,
    double textScale = 1.0,
    bool reducedMotion = true,
    void Function(ProviderContainer c)? before,
  }) async {
    useScreen(tester, size: size, textScale: textScale);
    if (reducedMotion) {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
          tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    }
    final c = ProviderContainer(overrides: [
      settingsBoxProvider.overrideWithValue(settings),
      heldOrdersBoxProvider.overrideWithValue(Hive.box('held_orders')),
      databaseProvider.overrideWithValue(db),
    ]);
    addTearDown(c.dispose);
    before?.call(c);
    await tester.pumpWidget(
        UncontrolledProviderScope(container: c, child: const POSApp()));
    await settle(tester);
    return c;
  }

  /// Loads the US sample shop the way setup does. [offer]: the first-run
  /// offer's stored state afterwards (answered by default, so nothing pops
  /// up).
  Future<void> loadSample(WidgetTester tester,
      {String offer = kGuideOfferAnswered}) async {
    await tester.runAsync(() async {
      final c = ProviderContainer(overrides: [
        settingsBoxProvider.overrideWithValue(settings),
        databaseProvider.overrideWithValue(db),
      ]);
      await loadSampleShop(
        db: db,
        settings: c.read(settingsProvider.notifier),
        box: settings,
        shop: sampleShopFor('US')!,
        country:
            (await CountryRepository.load()).firstWhere((x) => x.code == 'US'),
        heldOrders: Hive.box('held_orders'),
      );
      c.dispose();
    });
    await settings.put(kGuideOfferKey, offer);
  }

  Future<int> orderCount(WidgetTester tester) async =>
      (await tester.runAsync(() => db.select(db.orders).get()))!.length;
}

/// The [GuideTarget] with [id].
Finder guideTarget(String id) =>
    find.byWidgetPredicate((w) => w is GuideTarget && w.id == id,
        description: 'GuideTarget($id)');
