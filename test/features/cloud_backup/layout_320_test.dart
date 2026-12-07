import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'package:pos_app/core/build_flags.dart';
import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/features/cloud_backup/data/secure_store.dart';
import 'package:pos_app/features/cloud_backup/presentation/cloud_backup_screen.dart';
import 'package:pos_app/features/cloud_backup/presentation/cloud_backup_section.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_controller.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_providers.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_status.dart';

import '../../_support/temp_hive.dart';
import '../../app_root_retry_test.dart' show pumpUntil;
import 'cloud_test_support.dart';
import 'fake_supabase.dart';

/// The Cloud backup screens whose text changed when the key steps went
/// away, on the smallest phone (320 points wide) with the text size at
/// 2x: nothing overflows, in any state.
void main() {
  late Box<dynamic> settings;
  late FakeSupabase server;
  late MemorySecureStore store;
  late Directory work;
  final origins = <(String?, bool)>[];

  setUp(() async {
    settings = await openTempSettingsBox();
    server = FakeSupabase();
    store = MemorySecureStore();
    work = Directory.systemTemp.createTempSync('cloud_320');
    origins.clear();
    debugCloudBuildOverride = true;
    debugCloudPlatform = 'ios';
  });
  tearDown(() {
    debugCloudBuildOverride = null;
    debugCloudPlatform = null;
    if (work.existsSync()) work.deleteSync(recursive: true);
  });

  Future<void> signedIn() async {
    store.items[CloudSecrets.session] = jsonEncode(server.serverSession());
    await settings.put(kCloudKeychainOwnedKey, true);
  }

  Widget small(Widget home) => MaterialApp(
        builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: child!),
        home: home,
      );

  List<Override> overrides() => [
        settingsBoxProvider.overrideWithValue(settings),
        cloudConfigProvider.overrideWithValue(kFakeConfig),
        cloudHttpClientProvider.overrideWith((_) => server.client),
        cloudSecureStoreProvider.overrideWithValue(store),
        cloudWorkDirProvider.overrideWithValue(() async => work),
        cloudBillingFactoryProvider.overrideWithValue(FakeBilling.new),
        cloudSnapshotProvider.overrideWithValue(fakeSnapshot()),
        cloudInspectZipProvider.overrideWithValue(inspectBackupZip),
        cloudLinkLauncherProvider.overrideWithValue((_) async => false),
      ];

  Future<void> pumpSection(WidgetTester tester) async {
    await settings.put(kFeaturesKey, {Feature.cloudBackup.name: true});
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: overrides(),
      child: small(Scaffold(
          body: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: CloudBackupSection(
                  restoreZip: (z, {origin, warning = false}) async =>
                      origins.add((origin, warning)))))),
    ));
  }

  Future<void> waitFor(WidgetTester tester, Finder f) =>
      pumpUntil(tester, () => f.evaluate().isNotEmpty);

  /// Every Text on screen fits the 320-point screen.
  void expectFits(WidgetTester tester) {
    expect(tester.takeException(), isNull);
    for (final e in find.byType(Text).evaluate()) {
      final box = e.renderObject! as RenderBox;
      final right = box.localToGlobal(Offset.zero).dx + box.size.width;
      expect(right, lessThanOrEqualTo(320.5),
          reason: '"${(e.widget as Text).data}" runs off the screen');
    }
  }

  testWidgets('signed out: the intro, the plain statement and the button',
      (tester) async {
    await pumpSection(tester);
    await waitFor(tester, find.byKey(const ValueKey('cloud-apple-sign-in')));
    expect(find.text(kCloudIntro), findsOneWidget);
    expect(find.text(kCloudStoredPlain), findsOneWidget);
    expectFits(tester);
  });

  /// Taps each legal link while nothing can open it: the links and the
  /// message with the address fit too.
  Future<void> expectLegalLinksFit(WidgetTester tester) async {
    for (final (key, address) in [
      ('cloud-terms', 'https://onepiece92.github.io/openPOS/terms.html'),
      ('cloud-privacy', 'https://onepiece92.github.io/openPOS/privacy.html'),
    ]) {
      final link = find.byKey(ValueKey(key));
      await tester.ensureVisible(link);
      await tester.pump();
      await tester.tap(link);
      await tester.pump();
      await tester.pump();
      expect(find.textContaining(address), findsOneWidget);
      expectFits(tester);
    }
  }

  testWidgets('signed in, no subscription: plans and the plain statement',
      (tester) async {
    server.access = 'none';
    await signedIn();
    await pumpSection(tester);
    await waitFor(tester, find.text(r'$0.99 / month'));
    expect(find.text(kCloudStoredPlain), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    expectFits(tester);
    await expectLegalLinksFit(tester);
  });

  testWidgets('ready, no backups yet', (tester) async {
    await signedIn();
    await pumpSection(tester);
    await waitFor(tester, find.text(kCloudNoBackups));
    expect(find.byType(TextField), findsNothing);
    expectFits(tester);
  });

  testWidgets(
      'ready with a backup: the list, the restore dialog, and the damaged '
      'message', (tester) async {
    const id = 'aaaaaaaa-0000-4000-8000-00000000000a';
    final bytes = backupZipBytes();
    server.objects['$kFakeUserId/$id.opcb'] = bytes;
    server.backups.add({
      'id': id,
      'object_path': '$kFakeUserId/$id.opcb',
      'size_bytes': bytes.length,
      'kind': 'manual',
      'device_id': '99999999-9999-4999-8999-999999999999',
      'device_name': 'A device with quite a long name, front counter',
      'created_at': '2026-11-20T10:00:00Z',
      // Not this file's: the download is refused as damaged.
      'sha256': 'ab' * 32,
    });
    await signedIn();
    await settings.put(kCloudDeviceHistoryKey, true);
    await settings.put(
        kCloudLastBackupAtKey, DateTime.utc(2026, 11, 25).toIso8601String());
    await pumpSection(tester);
    final row = find.byKey(const ValueKey('cloud-restore-$id'));
    await waitFor(tester, row);
    expect(find.text(kCloudMissingBackups), findsOneWidget);
    expectFits(tester);

    await tester.ensureVisible(row);
    await tester.pump();
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('cloud-restore-confirm-text')),
        findsOneWidget);
    expectFits(tester);

    await tester.tap(find.byKey(const ValueKey('cloud-restore-confirm')));
    await waitFor(tester, find.text(kCloudDamaged));
    expect(origins, isEmpty, reason: 'nothing was restored');
    expectFits(tester);
  });

  testWidgets(
      'lapsed (restore only): the red line, the plans, Restore purchases '
      'and the list', (tester) async {
    const id = 'aaaaaaaa-0000-4000-8000-00000000000a';
    server.access = 'read';
    server.backups.add({
      'id': id,
      'object_path': '$kFakeUserId/$id.opcb',
      'size_bytes': 12345678,
      'kind': 'auto',
      'device_id': '99999999-9999-4999-8999-999999999999',
      'device_name': 'A device with quite a long name, front counter',
      'created_at': '2026-11-20T10:00:00Z',
      'sha256': 'ab' * 32,
    });
    await signedIn();
    await settings.put(kCloudDeviceHistoryKey, true);
    await pumpSection(tester);
    await waitFor(tester, find.text(r'$9.99 / year'));
    expect(find.text(kCloudReadOnly), findsOneWidget);
    expect(find.text(r'$0.99 / month'), findsOneWidget);
    expect(find.text(kCloudRestorePurchases), findsOneWidget);
    expect(find.text(kCloudManageSubscription), findsOneWidget);
    expect(find.byKey(const ValueKey('cloud-restore-$id')), findsOneWidget);
    expect(
        find.byKey(const ValueKey('cloud-delete-backup-$id')), findsOneWidget);
    expectFits(tester);

    // "Manage subscription" could not open: the message fits too.
    final manage = find.byKey(const ValueKey('cloud-manage-subscription'));
    await tester.ensureVisible(manage);
    await tester.pump();
    await tester.tap(manage);
    await tester.pump();
    await tester.pump();
    expect(find.text(kCloudManageFailed), findsOneWidget);
    expectFits(tester);
    await expectLegalLinksFit(tester);
  });

  testWidgets('the screen before the feature is on: "Turn on Cloud backup"',
      (tester) async {
    await settings.put(kFeaturesKey, {Feature.cloudBackup.name: false});
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
        overrides: overrides(), child: small(const CloudBackupScreen())));
    await tester.pump();
    expect(find.byKey(const ValueKey('cloud-turn-on')), findsOneWidget);
    expect(find.text(kCloudTurnOnBody), findsOneWidget);
    expect(kCloudTurnOnBody, contains('not encrypted by the app'));
    expect(
        kCloudTurnOnBody,
        startsWith('Cloud backup keeps a copy of your shop off this device, '
            'so you can restore it by signing in with Apple. '));
    expect(kCloudTurnOnBody, isNot(contains('phone')), reason: 'or an iPad');
    // What switching it off does, and how long stored backups last.
    expect(find.text(kCloudOffNote), findsOneWidget);
    expect(
        kCloudOffNote,
        'Turning Cloud backup off stops new backups. The most recent backups '
        'already stored '
        'are kept while your subscription is active. After a subscription '
        'ends you can restore them for 45 days; after that they may be '
        'deleted. Your subscription continues until you cancel it in the App '
        'Store.');
    expectFits(tester);
    expect(server.count + store.reads, 0, reason: 'nothing until it is on');
  });
}
