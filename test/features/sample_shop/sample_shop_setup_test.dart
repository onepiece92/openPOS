import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'package:pos_app/core/database/app_database.dart';
import 'package:pos_app/core/providers/database_provider.dart';
import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/features/onboarding/domain/locale_country.dart';
import 'package:pos_app/features/onboarding/presentation/onboarding_notifier.dart';
import 'package:pos_app/features/onboarding/presentation/onboarding_screen.dart';
import 'package:pos_app/features/sample_shop/data/sample_shop_loader.dart';
import 'package:pos_app/features/sample_shop/presentation/sample_shop_banner.dart';
import 'package:pos_app/features/sample_shop/presentation/setup_choice.dart';
import 'package:pos_app/features/settings/data/factory_reset.dart';

import '../../_support/sales.dart';
import '../../_support/temp_hive.dart';
import '../../_support/test_db.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Box<dynamic> box;
  late AppDatabase db;
  late ProviderContainer c;

  setUp(() async {
    box = await openTempSettingsBox(more: ['held_orders']);
    db = openInMemoryDatabase();
    addTearDown(db.close);
  });

  Future<GoRouter> pump(WidgetTester tester, {String? region}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(900, 1800);
    addTearDown(tester.view.reset);
    c = ProviderContainer(overrides: [
      settingsBoxProvider.overrideWithValue(box),
      databaseProvider.overrideWithValue(db),
      deviceRegionProvider.overrideWithValue(region),
    ]);
    addTearDown(c.dispose);
    final router = GoRouter(initialLocation: '/onboarding', routes: [
      GoRoute(
          path: '/onboarding', builder: (_, __) => const OnboardingScreen()),
      GoRoute(path: '/pos', builder: (_, __) => const Text('POS home')),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
        container: c, child: MaterialApp.router(routerConfig: router)));
    await tester.pumpAndSettle();
    return router;
  }

  String path(GoRouter r) => r.routerDelegate.currentConfiguration.uri.path;

  testWidgets('an empty shop is offered both ways to start', (tester) async {
    await pump(tester);
    expect(find.text(kSetUpMyShop), findsOneWidget);
    expect(find.text(kTrySampleShop), findsOneWidget);
    await tester.tap(find.text(kSetUpMyShop));
    await tester.pumpAndSettle();
    expect(find.text('What kind of business?'), findsOneWidget);
  });

  testWidgets('a shop with data is not offered the sample shop',
      (tester) async {
    await tester.runAsync(() => seedProduct(db, sku: 'MINE'));
    await pump(tester);
    expect(find.text(kTrySampleShop), findsNothing);
    expect(find.text('What kind of business?'), findsOneWidget);
  });

  testWidgets('a held ticket alone: not offered the sample shop either',
      (tester) async {
    await Hive.box<dynamic>('held_orders').put('t1', {'id': 't1'});
    await pump(tester);
    expect(find.text(kTrySampleShop), findsNothing);
    expect(find.text('What kind of business?'), findsOneWidget);
  });

  testWidgets(
      'the sample path asks only the country (the region\'s pre-selected), '
      'then opens the POS loaded', (tester) async {
    final router = await pump(tester, region: 'KE');
    await tester.tap(find.text(kTrySampleShop));
    await tester.pumpAndSettle();
    expect(find.text(kSamplePickerTitle), findsOneWidget);
    for (final name in [
      'United States',
      'Philippines',
      'India',
      'Zimbabwe',
      'Kenya',
      'Germany',
      'Nepal'
    ]) {
      expect(find.text(name), findsOneWidget);
    }
    // Each tile says the shop, currency and tax it opens with.
    expect(find.text('Corner Tuck Shop  •  USD (\$)  •  VAT 15.5%'),
        findsOneWidget);
    expect(
        find.text('Eck-Café  •  EUR (€)  •  MwSt. 19% / 7%'), findsOneWidget);
    expect(find.text('Corner Kirana  •  INR (₹)  •  GST 5%'), findsOneWidget);
    expect(
        find.text('Corner Shop  •  USD (\$)  •  Sales tax (example rate) 8%'),
        findsOneWidget);
    final kenya = tester
        .widget<ListTile>(find.byKey(const ValueKey('sample-country-KE')));
    expect(kenya.selected, isTrue);

    await tester.tap(find.byKey(const ValueKey('sample-country-NP')));
    await tester.pump();
    await tester.runAsync(() async {
      await tester.tap(find.text(kOpenSampleShop));
      for (var i = 0; i < 200 && path(router) != '/pos'; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump();
      }
    });
    await tester.pumpAndSettle();
    expect(path(router), '/pos');
    expect(box.get(kSampleShopKey), 'NP');
    final s = c.read(settingsProvider);
    expect(s.onboardingComplete, isTrue);
    expect(s.currencyCode, 'NPR');
    // The sample shop chosen in setup: the first guide is offered once.
    expect(box.get(kGuideOfferKey), kGuideOfferPending);
    expect(await tester.runAsync(() => db.select(db.orders).get()),
        hasLength(kSampleOrderCount));
  });

  testWidgets('a region outside the seven: nothing pre-selected',
      (tester) async {
    await pump(tester, region: 'GB');
    await tester.tap(find.text(kTrySampleShop));
    await tester.pumpAndSettle();
    final open = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, kOpenSampleShop));
    expect(open.onPressed, isNull);
  });

  testWidgets(
      'after "Start my real shop" the country is pre-filled, in '
      'the sample picker and in the wizard', (tester) async {
    await box.put(kSampleShopExitKey, 'PH');
    await pump(tester, region: 'US');
    await tester.tap(find.text(kTrySampleShop));
    await tester.pumpAndSettle();
    expect(
        tester
            .widget<ListTile>(find.byKey(const ValueKey('sample-country-PH')))
            .selected,
        isTrue);
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(kSetUpMyShop));
    await tester.pumpAndSettle();
    expect(find.byType(SetupWizard), findsOneWidget);
    // The wizard's country step starts on the hint, not the region.
    expect(c.read(onboardingNotifierProvider).country?.code, 'PH');
  });

  group('banner', () {
    Future<List<String>> pumpBanner(WidgetTester tester,
        {required bool sample}) async {
      if (sample) await box.put(kSampleShopKey, 'US');
      await box.put(kOnboardingCompleteKey, true);
      c = ProviderContainer(overrides: [
        settingsBoxProvider.overrideWithValue(box),
        databaseProvider.overrideWithValue(db),
      ]);
      addTearDown(c.dispose);
      final exits = <String>[];
      final key = GlobalKey<NavigatorState>();
      await tester.pumpWidget(UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          navigatorKey: key,
          builder: (_, child) => SampleShopBanner(
            navigatorKey: key,
            onExit: (_) async => exits.add('exit'),
            child: child!,
          ),
          home: const Scaffold(body: Text('POS home')),
        ),
      ));
      await tester.pumpAndSettle();
      return exits;
    }

    testWidgets('shows on the sample shop; exit asks, then runs',
        (tester) async {
      final exits = await pumpBanner(tester, sample: true);
      expect(find.text(kSampleBannerText), findsOneWidget);
      expect(find.text('POS home'), findsOneWidget);
      await tester.tap(find.text(kSampleBannerButton));
      await tester.pumpAndSettle();
      expect(find.text(kSampleExitTitle), findsOneWidget);
      expect(find.text(kSampleExitBody), findsOneWidget);
      // Cancel: nothing happens.
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(exits, isEmpty);
      await tester.tap(find.text(kSampleBannerButton));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, kSampleBannerButton));
      await tester.pumpAndSettle();
      expect(exits, ['exit']);
    });

    testWidgets('a real shop has no banner', (tester) async {
      await pumpBanner(tester, sample: false);
      expect(find.text(kSampleBannerText), findsNothing);
      expect(find.byKey(const ValueKey('sample-shop-banner')), findsNothing);
    });
  });
}
