import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:path/path.dart' as p;

import 'package:pos_app/app_root.dart';
import 'package:pos_app/core/app_version.dart';
import 'package:pos_app/core/database/app_database.dart';
import 'package:pos_app/core/database/connection/native.dart';
import 'package:pos_app/core/providers/database_provider.dart';
import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/core/whats_new/whats_new_dialog.dart'
    show whatsNewShowing;
import 'package:pos_app/features/onboarding/data/country_repository.dart';
import 'package:pos_app/features/onboarding/presentation/onboarding_screen.dart';
import 'package:pos_app/features/sample_shop/data/sample_shop_data.dart';
import 'package:pos_app/features/sample_shop/data/sample_shop_loader.dart';
import 'package:pos_app/features/sample_shop/presentation/sample_shop_banner.dart';
import 'package:pos_app/features/sample_shop/presentation/setup_choice.dart';
import 'package:pos_app/features/settings/data/factory_reset.dart';
import 'package:pos_app/features/usage/data/usage_counter.dart';

import '../../app_root_retry_test.dart' show pumpUntil;

/// The sample shop in the whole app: the banner on the POS, and "Start my
/// real shop" back to setup with the country pre-filled.
void main() {
  late Directory docs;
  const channel = MethodChannel('plugins.flutter.io/path_provider');

  setUp(() {
    docs = Directory.systemTemp.createTempSync('pos_sample_app_');
    Hive.init(docs.path);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (_) async => docs.path);
  });
  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    await Hive.close();
    docs.deleteSync(recursive: true);
  });

  testWidgets(
      'the banner shows on the POS; Start my real shop erases the sample and '
      'returns to setup with the country pre-filled; What\'s new is kept',
      timeout: const Timeout(Duration(seconds: 90)), (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(900, 1600);
    addTearDown(tester.view.reset);
    final backup = File(p.join(docs.path, 'backups', 'auto', 'auto.zip'));
    await tester.runAsync(() async {
      final db = AppDatabase(
          NativeDatabase(File(p.join(docs.path, kDatabaseFileName))));
      final settings = await Hive.openBox<dynamic>('settings');
      await Hive.openBox<dynamic>('held_orders');
      await Hive.openBox<dynamic>(kUsageBoxName);
      final c = ProviderContainer(overrides: [
        databaseProvider.overrideWithValue(db),
      ]);
      await loadSampleShop(
        db: db,
        settings: c.read(settingsProvider.notifier),
        box: settings,
        shop: sampleShopFor('ZW')!,
        country: (await CountryRepository.load())
            .firstWhere((x) => x.code == 'ZW'),
        heldOrders: Hive.box<dynamic>('held_orders'),
      );
      c.dispose();
      await db.close();
      expect(settings.get(kWhatsNewSeenKey), kAppVersion);
      backup.parent.createSync(recursive: true);
      backup.writeAsBytesSync([9]);
    });

    await tester.pumpWidget(const AppRoot());
    final state = tester.state<AppRootState>(find.byType(AppRoot));
    await pumpUntil(
        tester, () => find.text(kSampleBannerText).evaluate().isNotEmpty);
    expect(find.text(kSampleBannerButton), findsOneWidget);
    expect(whatsNewShowing.value, isFalse);

    await tester.tap(find.text(kSampleBannerButton));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text(kSampleExitBody), findsOneWidget);
    // The confirm button runs AppRoot.exitSampleShop (the banner test
    // covers that hand-off); here it is started on the real clock, like
    // factory_reset_restart_test, so its file writes finish.
    await tester.tap(find.text('Cancel'));
    await tester.pump(const Duration(milliseconds: 300));
    late Future<void> exit;
    await tester.runAsync(() async {
      exit = state.exitSampleShop();
    });
    await pumpUntil(
        tester, () => find.byType(OnboardingScreen).evaluate().isNotEmpty);
    await pumpUntil(
        tester, () => find.text(kTrySampleShop).evaluate().isNotEmpty);
    expect(find.text(kSampleBannerText), findsNothing);
    await tester.runAsync(() => exit);

    final settings = Hive.box<dynamic>('settings');
    expect(settings.containsKey(kSampleShopKey), isFalse);
    expect(settings.containsKey(kFactoryResetPendingKey), isFalse);
    expect(settings.get(kOnboardingCompleteKey), isNull);
    expect(sampleExitCountry(settings), 'ZW');
    expect(settings.get(kWhatsNewSeenKey), kAppVersion,
        reason: 'What\'s new is not shown again');
    expect(backup.existsSync(), isTrue, reason: 'backups kept');
    final autoDir = Directory(p.join(docs.path, 'backups', 'auto'));
    expect(autoDir.listSync(), hasLength(1),
        reason: 'no backup was taken before the erase');
    final db = state.containerForTest.read(databaseProvider);
    expect(await tester.runAsync(() => db.select(db.products).get()), isEmpty);
    expect(await tester.runAsync(() => db.select(db.orders).get()), isEmpty);

    // The sample picker starts on the country the sample used.
    await tester.tap(find.text(kTrySampleShop));
    await tester.pumpAndSettle();
    expect(
        tester
            .widget<ListTile>(find.byKey(const ValueKey('sample-country-ZW')))
            .selected,
        isTrue);

    await tester.runAsync(() async {
      await tester.pumpWidget(const SizedBox());
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
  });
}
