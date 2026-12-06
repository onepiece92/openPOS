import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'package:pos_app/core/build_flags.dart';
import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/features/cloud_backup/config.dart';
import 'package:pos_app/features/cloud_backup/data/models.dart';
import 'package:pos_app/features/cloud_backup/data/secure_store.dart';
import 'package:pos_app/features/cloud_backup/presentation/cloud_backup_section.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_controller.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_providers.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_status.dart';

import '../../_support/temp_hive.dart';
import '../../app_root_retry_test.dart' show pumpUntil;
import 'cloud_test_support.dart';
import 'fake_supabase.dart';

/// What the Cloud backup section shows a signed-in user for each answer
/// the server's `my_access()` can give: `upload` (subscribed), `read`
/// (lapsed: restore only, for a while) and `none`.
///
/// The rule: without an active plan the store's plan buttons and "Restore
/// purchases" are always there, so a lapsed subscriber can subscribe
/// again without leaving the screen. The backup list, Restore and Delete
/// stay as they are.
void main() {
  late Box<dynamic> settings;
  late FakeSupabase server;
  late FakeBilling billing;
  late MemorySecureStore store;
  late Directory work;

  const idA = 'aaaaaaaa-0000-4000-8000-00000000000a';
  final monthly =
      find.byKey(const ValueKey('cloud-plan-${CloudConfig.monthlyProductId}'));
  final yearly =
      find.byKey(const ValueKey('cloud-plan-${CloudConfig.yearlyProductId}'));
  final restorePurchases =
      find.byKey(const ValueKey('cloud-restore-purchases'));
  final backUpNow = find.byKey(const ValueKey('cloud-back-up-now'));
  final readOnly = find.byKey(const ValueKey('cloud-read-only'));
  final restoreA = find.byKey(const ValueKey('cloud-restore-$idA'));
  final deleteA = find.byKey(const ValueKey('cloud-delete-backup-$idA'));

  setUp(() async {
    settings = await openTempSettingsBox();
    billing = FakeBilling();
    store = MemorySecureStore();
    work = Directory.systemTemp.createTempSync('cloud_access');
    debugCloudBuildOverride = true;
    debugCloudPlatform = 'ios';
  });
  tearDown(() {
    debugCloudBuildOverride = null;
    debugCloudPlatform = null;
    if (work.existsSync()) work.deleteSync(recursive: true);
  });

  /// A signed-in account whose server answers [access], with one backup
  /// from this device.
  Future<void> account(String access, {bool withBackup = true}) async {
    server = FakeSupabase(access: access);
    store.items[CloudSecrets.session] = jsonEncode(server.serverSession());
    await settings.put(kCloudKeychainOwnedKey, true);
    await settings.put(kCloudDeviceHistoryKey, true);
    if (!withBackup) return;
    final bytes = backupZipBytes();
    server.objects['$kFakeUserId/$idA.opcb'] = bytes;
    server.backups.add({
      'id': idA,
      'object_path': '$kFakeUserId/$idA.opcb',
      'size_bytes': bytes.length,
      'kind': 'manual',
      'device_id': '99999999-9999-4999-8999-999999999999',
      'device_name': 'Old iPad',
      'created_at': '2026-11-20T10:00:00Z',
      'sha256': sha256OfBytes(bytes),
    });
  }

  Future<void> pump(WidgetTester tester) async {
    await settings.put(kFeaturesKey, {Feature.cloudBackup.name: true});
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        settingsBoxProvider.overrideWithValue(settings),
        cloudConfigProvider.overrideWithValue(kFakeConfig),
        cloudHttpClientProvider.overrideWith((_) => server.client),
        cloudSecureStoreProvider.overrideWithValue(store),
        cloudWorkDirProvider.overrideWithValue(() async => work),
        cloudBillingFactoryProvider.overrideWithValue(() => billing),
        cloudSnapshotProvider.overrideWithValue(fakeSnapshot()),
        cloudInspectZipProvider.overrideWithValue(inspectBackupZip),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: ListView(children: [
            CloudBackupSection(
                restoreZip: (z, {origin, warning = false}) async {}),
          ]),
        ),
      ),
    ));
  }

  Future<void> waitFor(WidgetTester tester, Finder f) =>
      pumpUntil(tester, () => f.evaluate().isNotEmpty);

  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.ensureVisible(f);
    await tester.pump();
    await tester.tap(f);
    await tester.pump();
  }

  bool enabled(WidgetTester tester, Finder f) =>
      tester.widget<ButtonStyleButton>(f).onPressed != null;

  testWidgets(
      'upload (subscribed): Back up now, the list with Restore and Delete; '
      'nothing to buy', (tester) async {
    await account('upload');
    await pump(tester);
    await waitFor(tester, restoreA);
    expect(enabled(tester, backUpNow), isTrue);
    expect(readOnly, findsNothing);
    expect(enabled(tester, restoreA), isTrue);
    expect(tester.widget<IconButton>(deleteA).onPressed, isNotNull);
    expect(monthly, findsNothing);
    expect(yearly, findsNothing);
    expect(restorePurchases, findsNothing);
    expect(billing.loads, 0, reason: 'the store is not asked for plans');
  });

  testWidgets(
      'read (lapsed): the list with Restore and Delete, Back up now off, '
      "and the store's plans with Restore purchases", (tester) async {
    await account('read');
    await pump(tester);
    await waitFor(tester, restoreA);
    // As before: the red line, Back up now greyed out, the list usable.
    expect(find.text(kCloudReadOnly), findsOneWidget);
    expect(enabled(tester, backUpNow), isFalse);
    expect(enabled(tester, restoreA), isTrue);
    expect(tester.widget<IconButton>(deleteA).onPressed, isNotNull);
    // The way back to a subscription, at the store's own prices.
    await waitFor(tester, monthly);
    expect(find.text(r'$0.99 / month'), findsOneWidget);
    expect(find.text(r'$9.99 / year'), findsOneWidget);
    expect(enabled(tester, monthly), isTrue);
    expect(enabled(tester, yearly), isTrue);
    expect(find.text(kCloudRestorePurchases), findsOneWidget);
    expect(enabled(tester, restorePurchases), isTrue);
    // Before any tap: nothing bought, nothing sent to verify-purchase.
    expect(billing.bought, isEmpty);
    expect(billing.restores, 0);
    expect(server.verifyPurchases, 0);
  });

  testWidgets(
      'read (lapsed): buying a plan brings the screen back to ready, with '
      'the list still there', (tester) async {
    await account('read');
    await pump(tester);
    await waitFor(tester, monthly);
    await tap(tester, yearly);
    await pumpUntil(tester, () => server.verifyPurchases == 1);
    expect(billing.bought, [(CloudConfig.yearlyProductId, kFakeUserId)]);
    await pumpUntil(
        tester,
        () =>
            readOnly.evaluate().isEmpty &&
            restoreA.evaluate().isNotEmpty &&
            monthly.evaluate().isEmpty);
    expect(enabled(tester, backUpNow), isTrue);
    expect(restorePurchases, findsNothing);
    expect(find.byKey(const ValueKey('cloud-error')), findsNothing);
    expect(CloudStatusCache(settings).access, 'upload');
  });

  testWidgets(
      'read (lapsed): Restore purchases brings the screen back to ready',
      (tester) async {
    await account('read');
    await pump(tester);
    await waitFor(tester, restorePurchases);
    billing.entitlement =
        PurchaseEvent(CloudConfig.monthlyProductId, 'header.payload.signature');
    await tap(tester, restorePurchases);
    await pumpUntil(tester, () => server.verifyPurchases >= 1);
    expect(billing.restores, 1);
    await pumpUntil(tester,
        () => readOnly.evaluate().isEmpty && restoreA.evaluate().isNotEmpty);
    expect(enabled(tester, backUpNow), isTrue);
    expect(monthly, findsNothing);
  });

  testWidgets(
      'read (lapsed): a purchase the server cannot confirm says so, and '
      'the list stays', (tester) async {
    await account('read');
    await pump(tester);
    await waitFor(tester, monthly);
    // Not a StoreKit 2 transaction: verify-purchase refuses it.
    billing.emit(PurchaseEvent(CloudConfig.monthlyProductId, 'not-a-jws'));
    await waitFor(tester, find.text(kCloudPurchaseUnconfirmed));
    expect(find.text(kCloudReadOnly), findsOneWidget);
    expect(restoreA, findsOneWidget);
    expect(monthly, findsOneWidget);
    expect(restorePurchases, findsOneWidget);
  });

  testWidgets(
      "none: the subscribe step, with the store's plans and Restore "
      'purchases; what is left is listed with Delete only', (tester) async {
    await account('none');
    await pump(tester);
    await waitFor(tester, monthly);
    expect(find.text(kCloudSubscribeBody), findsOneWidget);
    expect(find.text(r'$0.99 / month'), findsOneWidget);
    expect(find.text(r'$9.99 / year'), findsOneWidget);
    expect(enabled(tester, restorePurchases), isTrue);
    expect(backUpNow, findsNothing);
    expect(readOnly, findsNothing);
    // The server lists at any access level but refuses a download.
    expect(server.paths.where((p) => p.contains('list-backups')).length, 1);
    expect(restoreA, findsNothing);
    expect(tester.widget<IconButton>(deleteA).onPressed, isNotNull);
    // The account menu (Sign out, Delete account) is there all the same.
    expect(find.byKey(const ValueKey('cloud-account-menu')), findsOneWidget);
  });

  testWidgets('none: buying a plan opens the ready screen', (tester) async {
    await account('none', withBackup: false);
    await pump(tester);
    await waitFor(tester, monthly);
    await tap(tester, monthly);
    await waitFor(tester, find.text(kCloudNoBackups));
    expect(billing.bought, [(CloudConfig.monthlyProductId, kFakeUserId)]);
    expect(monthly, findsNothing);
    expect(restorePurchases, findsNothing);
  });
}
