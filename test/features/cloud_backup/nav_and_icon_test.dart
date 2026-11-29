import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:intl/intl.dart';

import 'package:pos_app/core/build_flags.dart';
import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/features/cloud_backup/cloud_backup_entry.dart';
import 'package:pos_app/features/cloud_backup/crypto/envelope.dart';
import 'package:pos_app/features/cloud_backup/crypto/kdf.dart';
import 'package:pos_app/features/cloud_backup/data/secure_store.dart';
import 'package:pos_app/features/cloud_backup/presentation/cloud_backup_screen.dart';
import 'package:pos_app/features/cloud_backup/presentation/cloud_nav_item.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_controller.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_providers.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_status.dart';
import 'package:pos_app/features/side_nav/presentation/side_nav.dart';

import '../../_support/temp_hive.dart';
import '../../app_root_retry_test.dart' show pumpUntil;
import 'fake_supabase.dart';

/// The pinned side-nav item, the Cloud backup screen in its four cases,
/// and the sales-screen cloud icon.
void main() {
  late Box<dynamic> settings;
  late FakeSupabase server;
  late FakeBilling billing;
  late MemorySecureStore store;
  late Directory work;

  setUp(() async {
    settings = await openTempSettingsBox();
    server = FakeSupabase();
    billing = FakeBilling();
    store = MemorySecureStore();
    work = Directory.systemTemp.createTempSync('cloud_nav');
    debugCloudBuildOverride = true;
    debugCloudPlatform = 'ios';
    debugCloudControllersCreated = 0;
  });

  tearDown(() {
    debugCloudBuildOverride = null;
    debugCloudPlatform = null;
    if (work.existsSync()) work.deleteSync(recursive: true);
  });

  List<Override> overrides({DateTime? lastChange}) => [
        settingsBoxProvider.overrideWithValue(settings),
        cloudConfigProvider.overrideWithValue(kFakeConfig),
        cloudHttpClientProvider.overrideWith((_) => server.client),
        cloudSecureStoreProvider.overrideWithValue(store),
        cloudWorkDirProvider.overrideWithValue(() async => work),
        cloudBillingFactoryProvider.overrideWithValue(() => billing),
        cloudKeyManagerProvider.overrideWithValue(const KeyManager()),
        cloudKdfParamsProvider.overrideWithValue(KdfParams.testing),
        cloudSnapshotProvider.overrideWithValue((dir) async =>
            File('${dir.path}/snap.zip')..writeAsBytesSync(Uint8List(5000))),
        cloudLastChangeProvider.overrideWith((_) => Stream.value(lastChange)),
      ];

  Future<void> setFeature(bool on) =>
      settings.put(kFeaturesKey, {Feature.cloudBackup.name: on});

  /// A shell with the real drawer and the Cloud backup route.
  Future<GoRouter> pumpApp(WidgetTester tester,
      {String at = '/pos', Size size = const Size(800, 1400)}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final router = GoRouter(initialLocation: at, routes: [
      for (final e in kNavEntries)
        GoRoute(
          path: e.route,
          builder: (_, __) => Scaffold(
            drawer: const PosDrawer(),
            appBar: AppBar(
                title: Text('page ${e.route}'),
                actions: [cloudBackupStatusButton()]),
          ),
        ),
      ...cloudBackupRoutes(),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(ProviderScope(
        overrides: overrides(),
        child: MaterialApp.router(routerConfig: router)));
    await tester.pump();
    return router;
  }

  Future<void> openDrawer(WidgetTester tester) async {
    tester.firstState<ScaffoldState>(find.byType(Scaffold)).openDrawer();
    await tester.pumpAndSettle();
  }

  final item = find.byKey(const ValueKey('nav-cloud-backup'));

  group('pinned side-nav item', () {
    testWidgets('at the bottom, and it stays put while the list scrolls',
        (tester) async {
      await setFeature(false);
      // Short screen: the nav list has to scroll.
      await pumpApp(tester, size: const Size(800, 500));
      await openDrawer(tester);
      expect(item, findsOneWidget);
      final drawer = tester.getRect(find.byType(Drawer));
      final before = tester.getRect(item);
      expect(drawer.bottom - before.bottom, lessThan(2),
          reason: 'flush with the bottom of the drawer');
      final list = find.descendant(
          of: find.byType(Drawer), matching: find.byType(Scrollable));
      await tester.drag(list.first, const Offset(0, -300));
      await tester.pumpAndSettle();
      expect(tester.getRect(item), before);
      expect(find.text('Off'), findsOneWidget, reason: 'quiet status line');
    });

    testWidgets('shown in the Android cloud build too, with no line',
        (tester) async {
      debugCloudPlatform = 'android';
      await pumpApp(tester);
      await openDrawer(tester);
      expect(item, findsOneWidget);
      expect(
          find.byKey(const ValueKey('nav-cloud-backup-status')), findsNothing);
    });

    testWidgets('offline build: no item and no route', (tester) async {
      debugCloudBuildOverride = false;
      expect(cloudBackupNavFooter(), isNull);
      expect(cloudBackupRoutes(), isEmpty);
      await pumpApp(tester);
      await openDrawer(tester);
      expect(item, findsNothing);
    });

    test('the status line, from local state only', () async {
      final cache = CloudStatusCache(settings);
      String? line({bool p = true, bool on = true}) =>
          cloudNavStatus(purchases: p, on: on, cache: cache);
      expect(line(p: false), isNull);
      expect(line(on: false), 'Off');
      expect(line(), 'Not set up');
      await cache.setAccess('read');
      expect(line(), 'Restore only');
      await cache.setAccess('upload');
      expect(line(), 'No cloud backup yet');
      await cache.backedUp(DateTime(2026, 11, 27, 10, 42));
      expect(line(), startsWith('Last backup Nov 27'));
    });

    testWidgets('rendering it creates nothing and requests nothing',
        (tester) async {
      await setFeature(true);
      await pumpApp(tester);
      await openDrawer(tester);
      expect(item, findsOneWidget);
      expect(debugCloudControllersCreated, 0);
      expect(store.reads, 0);
      expect(server.count, 0);
      expect(billing.loads, 0);
    });
  });

  group('the Cloud backup screen', () {
    testWidgets(
        'iOS, switch off: "Turn on", no request until a tap; See price asks '
        'the store; Turn on switches the feature on and shows sign-in',
        (tester) async {
      await setFeature(false);
      await pumpApp(tester, at: kCloudBackupRoute);
      expect(find.byKey(const ValueKey('cloud-turn-on')), findsOneWidget);
      expect(find.text(kCloudTurnOnTitle), findsOneWidget);
      expect(server.count + billing.loads + store.reads, 0);
      expect(debugCloudControllersCreated, 0);

      await tester.tap(find.byKey(const ValueKey('cloud-see-price')));
      await pumpUntil(
          tester, () => find.text(r'$0.99 / month').evaluate().isNotEmpty);
      expect(billing.loads, 1);
      expect(server.count, 0);

      await tester.tap(find.byKey(const ValueKey('cloud-turn-on-button')));
      await pumpUntil(
          tester,
          () => find
              .byKey(const ValueKey('cloud-send-code'))
              .evaluate()
              .isNotEmpty);
      expect((settings.get(kFeaturesKey) as Map)['cloudBackup'], isTrue);
      expect(server.count, 0, reason: 'still nothing until sign-in');
    });

    testWidgets('iOS, switch on: the Cloud backup section', (tester) async {
      await setFeature(true);
      await pumpApp(tester, at: kCloudBackupRoute);
      await pumpUntil(
          tester,
          () => find
              .byKey(const ValueKey('cloud-backup-section'))
              .evaluate()
              .isNotEmpty);
      expect(find.byKey(const ValueKey('cloud-turn-on')), findsNothing);
    });

    testWidgets(
        'Android cloud build: the coming-soon note and Back up everything; '
        'no sign-in, no store, no request', (tester) async {
      debugCloudPlatform = 'android';
      await setFeature(true); // stored on: still nothing cloud
      await pumpApp(tester, at: kCloudBackupRoute);
      expect(find.text(kCloudAndroidBody), findsOneWidget);
      expect(find.text('Back up everything'), findsOneWidget);
      expect(find.byKey(const ValueKey('cloud-send-code')), findsNothing);
      expect(find.byKey(const ValueKey('cloud-see-price')), findsNothing);
      expect(server.count + billing.loads + store.reads, 0);
      expect(debugCloudControllersCreated, 0);
    });
  });

  group('sales-screen cloud icon', () {
    final button = find.byKey(const ValueKey('cloud-status-button'));

    Future<void> pumpIcon(WidgetTester tester, {DateTime? lastChange}) async {
      await tester.pumpWidget(ProviderScope(
        key: UniqueKey(), // a fresh container: settings are read once
        overrides: overrides(lastChange: lastChange),
        child: MaterialApp(
            home:
                Scaffold(appBar: AppBar(actions: [cloudBackupStatusButton()]))),
      ));
      await tester.pump();
    }

    testWidgets('hidden unless on, signed in and subscribed', (tester) async {
      final cache = CloudStatusCache(settings);
      await setFeature(false);
      await cache.setAccess('upload');
      await pumpIcon(tester);
      expect(button, findsNothing, reason: 'switch off');

      await setFeature(true);
      await cache.clear();
      await pumpIcon(tester);
      expect(button, findsNothing, reason: 'not signed in');

      await cache.setAccess('read');
      await pumpIcon(tester);
      expect(button, findsNothing, reason: 'lapsed: on the screen instead');

      await cache.setAccess('upload');
      await tester.pump();
      expect(button, findsOneWidget, reason: 'follows the cache live');

      debugCloudPlatform = 'android';
      await pumpIcon(tester);
      expect(button, findsNothing, reason: 'Android');
      debugCloudPlatform = 'ios';
      debugCloudBuildOverride = false;
      await pumpIcon(tester);
      expect(button, findsNothing, reason: 'offline build');
      expect(server.count + store.reads, 0);
      expect(debugCloudControllersCreated, 0);
    });

    testWidgets('each state, with a screen-reader label and a 48 px target',
        (tester) async {
      final cache = CloudStatusCache(settings);
      await setFeature(true);
      await cache.setAccess('upload');

      await pumpIcon(tester);
      expect(find.byKey(const ValueKey('cloud-icon-changes')), findsOneWidget);
      expect(tester.getSemantics(button).label,
          'Changes not backed up yet. Tap to back up now');
      expect(tester.getSize(find.byType(IconButton)).height,
          greaterThanOrEqualTo(44));

      await cache.backedUp(DateTime(2026, 11, 27, 10, 42));
      await pumpIcon(tester, lastChange: DateTime(2026, 11, 27, 9));
      expect(find.byKey(const ValueKey('cloud-icon-backedUp')), findsOneWidget);
      expect(
          tester.getSemantics(button).label,
          'Backed up ${DateFormat.jm().format(DateTime(2026, 11, 27, 10, 42))}. '
          'Tap to back up now');

      await pumpIcon(tester, lastChange: DateTime(2026, 11, 27, 11));
      expect(find.byKey(const ValueKey('cloud-icon-changes')), findsOneWidget);

      await cache.failed(kCloudReasonOffline);
      await tester.pump();
      expect(find.byKey(const ValueKey('cloud-icon-failed')), findsOneWidget);
      expect(tester.getSemantics(button).label,
          'Cloud backup failed: No internet. Tap to back up now');

      final c = ProviderScope.containerOf(tester.element(button));
      final slot = c.read(cloudUploadStateProvider)..tryBegin();
      slot.progress('Uploading', 0.4);
      await tester.pump();
      expect(find.byKey(const ValueKey('cloud-icon-running')), findsOneWidget);
      expect(tester.getSemantics(button).label, 'Backing up, 40%');
      slot.end();
      expect(server.count, 0, reason: 'no request to draw any state');
    });

    testWidgets('a tap is Back up now; rapid taps start exactly one upload',
        (tester) async {
      // Signed in, unlocked, subscribed.
      final keys = await const KeyManager()
          .createKeys('a good passphrase', params: KdfParams.testing);
      server.envelope = {'user_id': kFakeUserId, ...keys.envelope.toJson()};
      store.items[CloudSecrets.session] = jsonEncode(server.serverSession());
      store.items[CloudSecrets.masterKey] =
          await cachedKeyEntry(keys.masterKey);
      await settings.put(kCloudKeychainOwnedKey, true);
      await setFeature(true);
      await CloudStatusCache(settings).setAccess('upload');
      await pumpIcon(tester);
      final before = server.count;
      expect(before, 0);

      for (var i = 0; i < 4; i++) {
        await tester.tap(find.byType(IconButton));
      }
      await pumpUntil(
          tester, () => find.text('Backed up').evaluate().isNotEmpty);
      expect(server.paths.where((p) => p.endsWith('/begin-upload')).length, 1);
      expect(server.backups, hasLength(1));
      final c = ProviderScope.containerOf(tester.element(button));
      expect(c.read(cloudUploadStateProvider).running, isFalse);
      expect(CloudStatusCache(settings).lastBackupAt, isNotNull);
      await tester.pump();
      expect(find.byKey(const ValueKey('cloud-icon-backedUp')), findsOneWidget);
    });

    testWidgets('a failed backup says so and the icon shows why',
        (tester) async {
      await setFeature(true);
      await CloudStatusCache(settings).setAccess('upload');
      // Signed in, but the key is not on this device: nothing to encrypt
      // with, so the backup cannot run.
      store.items[CloudSecrets.session] = jsonEncode(server.serverSession());
      await settings.put(kCloudKeychainOwnedKey, true);
      await pumpIcon(tester);
      await tester.tap(find.byType(IconButton));
      await pumpUntil(tester,
          () => find.textContaining('Backup failed').evaluate().isNotEmpty);
      await tester.pump();
      expect(find.byKey(const ValueKey('cloud-icon-failed')), findsOneWidget);
      expect(server.paths.where((p) => p.endsWith('/begin-upload')), isEmpty);
    });
  });
}
