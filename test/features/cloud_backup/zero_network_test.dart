import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:path/path.dart' as p;

import 'package:pos_app/app.dart' show routerProvider;
import 'package:pos_app/app_root.dart';
import 'package:pos_app/core/app_version.dart';
import 'package:pos_app/core/build_flags.dart';
import 'package:pos_app/core/database/app_database.dart';
import 'package:pos_app/core/database/connection/native.dart';
import 'package:pos_app/core/providers/database_provider.dart';
import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/features/cart/domain/cart_item.dart';
import 'package:pos_app/features/cart/presentation/providers/cart_notifier.dart';
import 'package:pos_app/features/cloud_backup/config.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_providers.dart';
import 'package:pos_app/features/features/presentation/features_screen.dart';
import 'package:pos_app/features/settings/data/factory_reset.dart'
    show finishPendingFactoryResetOnLaunch;
import 'package:pos_app/features/side_nav/presentation/side_nav.dart';
import 'package:pos_app/startup.dart';
import 'package:pos_app/features/usage/data/usage_counter.dart';

import '../../_support/sales.dart';
import '../../app_root_retry_test.dart' show pumpUntil;

/// Counts every `dart:io` HttpClient anyone creates: the `http` package's
/// client is built on one, so any request the app could make goes through
/// here first.
class CountingHttpOverrides extends HttpOverrides {
  int clients = 0;
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    clients++;
    return super.createHttpClient(context);
  }
}

/// THE PROOF that Cloud backup is inert unless the user switches it on:
/// the whole app boots on real stores, and the main flows run (every
/// screen in the menu, Settings, Backup & Restore, Features, and a sale),
/// in a cloud build. With the feature off (iOS), and with it on but on
/// Android, no HTTP client is ever created, no Keychain, StoreKit or
/// background-task message is sent, and no Cloud backup controller exists.
void main() {
  late Directory docs;
  late CountingHttpOverrides http;
  final platformChannels = <String>[];
  final keychain = <String, String>{};
  const pathProvider = MethodChannel('plugins.flutter.io/path_provider');

  Iterable<String> cloudChannels() => platformChannels.where((c) =>
      c.contains('cloud_keychain') ||
      c.contains('cloud_background') ||
      c.contains('in_app_purchase') ||
      c.contains('sign_in_with_apple'));

  /// The Sign in with Apple plugin's channel only (never touched before
  /// the user taps the button).
  Iterable<String> appleChannels() =>
      platformChannels.where((c) => c.contains('sign_in_with_apple'));

  setUp(() {
    docs = Directory.systemTemp.createTempSync('pos_zero_net_');
    Hive.init(docs.path);
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    m.setMockMethodCallHandler(pathProvider, (_) async => docs.path);
    m.setMockMethodCallHandler(
        const MethodChannel('com.openpos/cloud_keychain'), (call) async {
      final args = (call.arguments as Map?) ?? const {};
      switch (call.method) {
        case 'read':
          return keychain[args['key']];
        case 'write':
          keychain[args['key'] as String] = args['value'] as String;
          return null;
        case 'delete':
          keychain.remove(args['key']);
          return null;
        case 'deleteAll':
          keychain.clear();
          return true;
      }
      return null;
    });
    platformChannels.clear();
    keychain.clear();
    // Every platform message, whoever sends it, is recorded first.
    m.allMessagesHandler = (channel, handler, message) {
      platformChannels.add(channel);
      return handler?.call(message);
    };
    http = CountingHttpOverrides();
    HttpOverrides.global = http;
    debugCloudBuildOverride = true;
    debugCloudControllersCreated = 0;
  });

  tearDown(() async {
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    m.allMessagesHandler = null;
    m.setMockMethodCallHandler(pathProvider, null);
    m.setMockMethodCallHandler(
        const MethodChannel('com.openpos/cloud_keychain'), null);
    HttpOverrides.global = null;
    debugCloudBuildOverride = null;
    debugCloudPlatform = null;
    await Hive.close(); // already closed by done()
    docs.deleteSync(recursive: true);
  });

  /// A shop with one product, set up and past onboarding, with Cloud backup
  /// stored as [cloudOn].
  Future<void> seedShop(WidgetTester tester, {required bool cloudOn}) async {
    await tester.runAsync(() async {
      final db = AppDatabase(
          NativeDatabase(File(p.join(docs.path, kDatabaseFileName))));
      await seedProduct(db, sku: 'TEA', stock: 10, price: 10);
      await db.close();
      final settings = await Hive.openBox<dynamic>('settings');
      await settings.putAll({
        'onboarding_complete': true,
        kWhatsNewSeenKey: kAppVersion,
        kFeaturesIntroSeen: true,
        kFeaturesKey: {
          ...FeatureFlags.defaults().toStored(),
          Feature.cloudBackup.name: cloudOn,
        },
      });
      final usage = await Hive.openBox<dynamic>(kUsageBoxName);
      await usage.put(kUsageDisclosureShownKey, true);
    });
  }

  /// Pumps (real clock between frames) until [f] finds something: route
  /// transitions run slower when the whole suite shares the machine.
  Future<void> waitFor(WidgetTester tester, Finder f) =>
      pumpUntil(tester, () => f.evaluate().isNotEmpty);

  Future<void> settle(WidgetTester tester, [int frames = 6]) async {
    for (var i = 0; i < frames; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  /// Boots the real app and runs the main flows; returns the container.
  Future<AppRootState> bootAndUse(WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    // Tall enough that every row of Features and Backup & Restore is built.
    tester.view.physicalSize = const Size(1000, 4000);
    addTearDown(tester.view.reset);
    // Started exactly as main() starts the app.
    final container = ProviderContainer();
    late Future<StartupResult> startup;
    await tester.runAsync(() async {
      startup = startUp(
        initHive: () async {}, // Hive.init(docs) above
        checkDatabase: () async {
          await checkDatabaseFileBeforeOpen();
          await container.read(databaseProvider).customSelect('SELECT 1').get();
        },
        finishFactoryReset: () => finishPendingFactoryResetOnLaunch(
            () => container.read(databaseProvider)),
      );
      await startup;
    });
    await tester.pumpWidget(AppRoot(container: container, startup: startup));
    final state = tester.state<AppRootState>(find.byType(AppRoot));
    await pumpUntil(tester, () => find.byType(Scaffold).evaluate().isNotEmpty);
    await settle(tester);
    final c = state.containerForTest;
    final router = c.read(routerProvider);

    // Every screen in the menu, then the settings screens.
    for (final route in [
      for (final e in kNavEntries) e.route,
      '/settings/backup',
      '/settings/profile',
      '/help/support',
      '/help/shortcuts',
    ]) {
      router.go(route);
      await settle(tester);
    }

    // A sale, start to finish.
    c.read(cartProvider.notifier).restoreItem(CartItem(
        productId: 1,
        name: 'TEA',
        unitPrice: 10,
        quantity: 2,
        isTaxable: true));
    router.go('/payment');
    await settle(tester);
    // Pay, and wait for the receipt: on a busy machine the move to it can
    // land after a later router.go and send the test to the wrong screen.
    await waitFor(tester, find.textContaining('Confirm & Charge'));
    await tester.tap(find.textContaining('Confirm & Charge'));
    await pumpUntil(
        tester,
        () => router.routerDelegate.currentConfiguration.uri.path
            .startsWith('/receipt'));
    await settle(tester);
    final db = c.read(databaseProvider);
    final orders = await tester.runAsync(() => db.select(db.orders).get());
    expect(orders, hasLength(1), reason: 'the sale went through');
    return state;
  }

  Future<void> done(WidgetTester tester) async {
    await tester.runAsync(() async {
      await tester.pumpWidget(const SizedBox());
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    // The receipt screen's review check (a 1 s timer) runs out, and the
    // writes it starts finish on the real clock.
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(seconds: 1));
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)));
    }
    // Hive is closed here, pumping, so writes the app started on the fake
    // clock can finish first.
    var closed = false;
    await tester.runAsync(() async {
      unawaited(Hive.close().then((_) => closed = true));
    });
    for (var i = 0; i < 100 && !closed; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)));
    }
    expect(closed, isTrue, reason: 'Hive closed');
  }

  testWidgets(
      'cloud build, iOS, Cloud backup OFF: the app runs, zero requests, '
      'no Keychain or StoreKit call, no cloud controller', (tester) async {
    debugCloudPlatform = 'ios';
    expect(cloudBackupAvailable, isTrue);
    await seedShop(tester, cloudOn: false);
    final state = await bootAndUse(tester);
    final router = state.containerForTest.read(routerProvider);

    router.go('/features');
    await settle(tester);
    // The last row: wait for the screen, then bring it into view.
    final row = find.byKey(const ValueKey('feature-cloudBackup'));
    final list = find.descendant(
        of: find.byType(FeaturesScreen), matching: find.byType(Scrollable));
    await pumpUntil(tester, () => list.evaluate().isNotEmpty);
    await tester.scrollUntilVisible(row, 300,
        scrollable: list.first, maxScrolls: 20);
    expect(row, findsOneWidget, reason: 'the switch exists, off');
    expect(
        find.text('Keeps a copy of your shop on our server. Optional and '
            'paid. Not encrypted by the app.'),
        findsOneWidget);

    router.go('/settings/backup');
    await settle(tester);
    expect(find.byKey(const ValueKey('cloud-backup-section')), findsNothing);
    await waitFor(tester, find.byKey(const ValueKey('backup-cloud-off')));
    expect(find.byKey(const ValueKey('backup-cloud-off')), findsOneWidget);
    router.go('/settings');
    await settle(tester);
    expect(find.byKey(const ValueKey('settings-cloud-backup')), findsNothing);

    // The pinned nav item and its screen: "Turn on", nothing looked up.
    router.go('/pos');
    await settle(tester);
    expect(find.byKey(const ValueKey('cloud-status-button')), findsNothing);
    tester
        .stateList<ScaffoldState>(find.byType(Scaffold))
        .lastWhere((s) => s.hasDrawer)
        .openDrawer();
    await settle(tester);
    await waitFor(tester, find.byKey(const ValueKey('nav-cloud-backup')));
    expect(find.byKey(const ValueKey('nav-cloud-backup')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('nav-cloud-backup')));
    await settle(tester);
    await waitFor(tester, find.byKey(const ValueKey('cloud-turn-on')));
    expect(find.byKey(const ValueKey('cloud-turn-on')), findsOneWidget);

    expect(http.clients, 0, reason: 'no HTTP client was ever created');
    expect(cloudChannels(), isEmpty);
    expect(debugCloudControllersCreated, 0);
    expect(identical(HttpOverrides.current, http), isTrue);
    await done(tester);
  });

  testWidgets(
      'cloud build, Android, Cloud backup stored ON: no Features row, no '
      'nav item, no route, no UI, zero requests', (tester) async {
    debugCloudPlatform = 'android'; // no store purchases
    expect(cloudBackupAvailable, isFalse);
    await seedShop(tester, cloudOn: true);
    final state = await bootAndUse(tester);
    final c = state.containerForTest;
    expect(c.read(featureFlagsProvider).cloudBackup, isFalse);

    final router = c.read(routerProvider);
    router.go('/features');
    await settle(tester);
    expect(find.byKey(const ValueKey('feature-cloudBackup')), findsNothing);
    expect(find.text('Cloud backup'), findsNothing);
    router.go('/settings/backup');
    await settle(tester);
    expect(find.byKey(const ValueKey('cloud-backup-section')), findsNothing);
    router.go('/settings');
    await settle(tester);
    expect(find.byKey(const ValueKey('settings-cloud-backup')), findsNothing);
    router.go('/pos');
    await settle(tester);
    expect(find.byKey(const ValueKey('cloud-status-button')), findsNothing);
    tester
        .stateList<ScaffoldState>(find.byType(Scaffold))
        .lastWhere((s) => s.hasDrawer)
        .openDrawer();
    await settle(tester);
    expect(find.byKey(const ValueKey('nav-cloud-backup')), findsNothing);
    expect(
        router.configuration.routes
            .whereType<GoRoute>()
            .any((r) => r.path == '/cloud-backup'),
        isFalse);

    expect(http.clients, 0);
    expect(cloudChannels(), isEmpty);
    expect(debugCloudControllersCreated, 0);
    await done(tester);
  });

  testWidgets(
      'offline build: no Cloud backup anywhere (no row, item or route), '
      'zero requests', (tester) async {
    debugCloudBuildOverride = false;
    debugCloudPlatform = 'ios';
    expect(cloudBackupAvailable, isFalse);
    await seedShop(tester, cloudOn: true);
    final state = await bootAndUse(tester);
    final router = state.containerForTest.read(routerProvider);
    router.go('/features');
    await settle(tester);
    expect(find.byKey(const ValueKey('feature-cloudBackup')), findsNothing);
    router.go('/pos');
    await settle(tester);
    tester
        .stateList<ScaffoldState>(find.byType(Scaffold))
        .lastWhere((s) => s.hasDrawer)
        .openDrawer();
    await settle(tester);
    expect(find.byKey(const ValueKey('nav-cloud-backup')), findsNothing);
    expect(
        router.configuration.routes
            .whereType<GoRoute>()
            .any((r) => r.path == '/cloud-backup'),
        isFalse);
    expect(http.clients, 0);
    expect(cloudChannels(), isEmpty);
    expect(debugCloudControllersCreated, 0);
    await done(tester);
  });

  testWidgets(
      'control: iOS with Cloud backup ON but nobody signed in shows the '
      'section, reads the Keychain, and still makes zero requests',
      (tester) async {
    debugCloudPlatform = 'ios';
    // Configured (an anon key), so the sign-in button shows.
    debugCloudConfig = const CloudConfig(
        supabaseUrl: 'https://ref.supabase.co', anonKey: 'anon-key');
    addTearDown(() => debugCloudConfig = null);
    await seedShop(tester, cloudOn: true);
    final state = await bootAndUse(tester);
    state.containerForTest.read(routerProvider).go('/settings/backup');
    await settle(tester);
    final section = find.byKey(const ValueKey('cloud-backup-section'));
    await waitFor(tester, section);
    expect(section, findsOneWidget);
    await waitFor(tester, find.byKey(const ValueKey('cloud-apple-sign-in')));
    expect(find.byKey(const ValueKey('cloud-apple-sign-in')), findsOneWidget);
    expect(debugCloudControllersCreated, greaterThan(0));
    expect(cloudChannels(), isNotEmpty, reason: 'the Keychain was read');
    // No HTTP, and nothing asked of Apple, until the user taps the button.
    expect(http.clients, 0);
    expect(appleChannels(), isEmpty);
    await done(tester);
  });
}
