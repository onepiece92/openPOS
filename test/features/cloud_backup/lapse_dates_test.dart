import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:intl/intl.dart';

import 'package:pos_app/core/build_flags.dart';
import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/features/cloud_backup/config.dart';
import 'package:pos_app/features/cloud_backup/data/secure_store.dart';
import 'package:pos_app/features/cloud_backup/presentation/cloud_backup_section.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_controller.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_providers.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_status.dart';

import '../../_support/temp_hive.dart';
import '../../app_root_retry_test.dart' show pumpUntil;
import 'cloud_test_support.dart';
import 'fake_supabase.dart';

/// What a lapsed account is told, from what the server returns:
///  * `read`: the date restore access ends (`read_only_until`), or the
///    wording without a date when the server sends none it can trust;
///  * `none` after a subscription (`entitlements` not empty): that cloud
///    backups are deleted after the restore-only days, and either that
///    none remain or the ones left, with Delete only;
///  * `none` with no subscription ever: nothing about deletion.
void main() {
  late Box<dynamic> settings;
  late FakeSupabase server;
  late MemorySecureStore store;
  late Directory work;

  const idA = 'aaaaaaaa-0000-4000-8000-00000000000a';
  const noDate = 'Your subscription has ended. You can still restore your '
      'cloud backups for a while, but not add new ones.';
  const noneLeft = 'There are no cloud backups in this account. After a '
      'subscription ends you can restore for 45 days; after that cloud '
      'backups may be deleted.';
  const someLeft = 'Restore access has ended. These cloud backups may now '
      'be deleted. Subscribe again while they still exist to restore them.';
  final readOnly = find.byKey(const ValueKey('cloud-read-only'));
  final lapsedNote = find.byKey(const ValueKey('cloud-lapsed-note'));
  final restoreA = find.byKey(const ValueKey('cloud-restore-$idA'));
  final deleteA = find.byKey(const ValueKey('cloud-delete-backup-$idA'));
  final monthly =
      find.byKey(const ValueKey('cloud-plan-${CloudConfig.monthlyProductId}'));

  const expired = {
    'platform': 'apple',
    'product_id': CloudConfig.monthlyProductId,
    'state': 'expired',
    'expires_at': '2026-10-01T00:00:00Z',
    'grace_until': null,
    'lapsed_at': '2026-10-01T00:00:00Z',
    'auto_renew': false,
  };

  setUp(() async {
    settings = await openTempSettingsBox();
    store = MemorySecureStore();
    work = Directory.systemTemp.createTempSync('cloud_lapse');
    debugCloudBuildOverride = true;
    debugCloudPlatform = 'ios';
  });
  tearDown(() {
    debugCloudBuildOverride = null;
    debugCloudPlatform = null;
    if (work.existsSync()) work.deleteSync(recursive: true);
  });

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
      'created_at': '2026-09-20T10:00:00Z',
      'sha256': sha256OfBytes(bytes),
    });
  }

  Future<void> pump(WidgetTester tester,
      {Size size = const Size(900, 2400), double textScale = 1}) async {
    await settings.put(kFeaturesKey, {Feature.cloudBackup.name: true});
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        settingsBoxProvider.overrideWithValue(settings),
        cloudConfigProvider.overrideWithValue(kFakeConfig),
        cloudHttpClientProvider.overrideWith((_) => server.client),
        cloudSecureStoreProvider.overrideWithValue(store),
        cloudWorkDirProvider.overrideWithValue(() async => work),
        cloudBillingFactoryProvider.overrideWithValue(FakeBilling.new),
        cloudSnapshotProvider.overrideWithValue(fakeSnapshot()),
        cloudInspectZipProvider.overrideWithValue(inspectBackupZip),
        cloudLinkLauncherProvider.overrideWithValue((_) async => true),
      ],
      child: MaterialApp(
        builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!),
        home: Scaffold(
          body: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: CloudBackupSection(
                restoreZip: (z, {origin, warning = false}) async {}),
          ),
        ),
      ),
    ));
  }

  Future<void> waitFor(WidgetTester tester, Finder f) =>
      pumpUntil(tester, () => f.evaluate().isNotEmpty);

  String text(WidgetTester tester, Finder f) => tester.widget<Text>(f).data!;

  void expectFits(WidgetTester tester) {
    expect(tester.takeException(), isNull);
    for (final e in find.byType(Text).evaluate()) {
      final box = e.renderObject! as RenderBox;
      final right = box.localToGlobal(Offset.zero).dx + box.size.width;
      expect(right, lessThanOrEqualTo(320.5),
          reason: '"${(e.widget as Text).data}" runs off the screen');
    }
  }

  group('read: the date restore access ends', () {
    testWidgets(
        "the server's date, as this device's local date and time, in "
        'place of "for a while"', (tester) async {
      await account('read');
      final until = DateTime.now().toUtc().add(const Duration(days: 12));
      server.readOnlyUntil = until.toIso8601String();
      await pump(tester);
      await waitFor(tester, readOnly);
      final shown = DateFormat.yMMMd().add_jm().format(until.toLocal());
      expect(
          text(tester, readOnly),
          'Your subscription has ended. You can still restore your cloud '
          'backups until $shown, but not add new ones. After that they may '
          'be deleted.');
      expect(text(tester, readOnly), isNot(contains('for a while')));
    });

    for (final (name, value) in <(String, Object?)>[
      ('missing', null),
      ('not a date', 'soon'),
      ('not a string', 1798761600),
      // No zone: the app cannot know which instant the server meant.
      ('a date with no time zone', '2099-01-01T00:00:00'),
      ('already past', '2020-01-01T00:00:00Z'),
    ]) {
      testWidgets('$name: the wording without a date', (tester) async {
        await account('read');
        server.readOnlyUntil = value;
        await pump(tester);
        await waitFor(tester, readOnly);
        expect(text(tester, readOnly), noDate);
        expect(restoreA, findsOneWidget, reason: 'the list is still there');
      });
    }

    testWidgets('fits at 320 px with 2x text', (tester) async {
      await account('read');
      server.readOnlyUntil = DateTime.now()
          .toUtc()
          .add(const Duration(days: 29, hours: 23))
          .toIso8601String();
      await pump(tester, size: const Size(320, 568), textScale: 2);
      await waitFor(tester, readOnly);
      expect(text(tester, readOnly), contains(' until '));
      expectFits(tester);
    });
  });

  group('none', () {
    testWidgets(
        'after a subscription, nothing left: how long a restore is '
        'possible, and that none remain', (tester) async {
      await account('none', withBackup: false);
      server.entitlements = [expired];
      await pump(tester);
      await waitFor(tester, monthly);
      expect(text(tester, lapsedNote), noneLeft);
      expect(find.byKey(const ValueKey('cloud-account-menu')), findsOneWidget);
      expect(find.byKey(const ValueKey('cloud-restore-purchases')),
          findsOneWidget);
    });

    testWidgets(
        'after a subscription, some left: listed with Delete only, no '
        'Restore; deleting the last one says none remain', (tester) async {
      await account('none');
      server.entitlements = [expired];
      await pump(tester);
      await waitFor(tester, deleteA);
      await waitFor(tester, monthly);
      expect(text(tester, lapsedNote), someLeft);
      expect(restoreA, findsNothing,
          reason: 'the server refuses downloads at none');
      expect(find.text('Restore'), findsNothing);
      expect(monthly, findsOneWidget);
      expect(find.byKey(const ValueKey('cloud-account-menu')), findsOneWidget);
      expect(find.byKey(const ValueKey('cloud-back-up-now')), findsNothing);

      await tester.ensureVisible(deleteA);
      await tester.pump();
      await tester.tap(deleteA);
      await tester.pumpAndSettle();
      await tester
          .tap(find.byKey(const ValueKey('cloud-delete-backup-confirm')));
      await pumpUntil(tester, () => deleteA.evaluate().isEmpty);
      expect(server.backups, isEmpty);
      expect(text(tester, lapsedNote), noneLeft);
    });

    testWidgets('some left: subscribing again brings them back, with Restore',
        (tester) async {
      await account('none');
      server.entitlements = [expired];
      await pump(tester);
      await waitFor(tester, monthly);
      expect(restoreA, findsNothing);
      await tester.ensureVisible(monthly);
      await tester.pump();
      await tester.tap(monthly);
      await waitFor(tester, restoreA);
      expect(lapsedNote, findsNothing);
      expect(server.backups.length, 1, reason: 'untouched on the server');
    });

    testWidgets('nothing on screen states a deletion as a timed fact',
        (tester) async {
      for (final withBackup in [true, false]) {
        await account('none', withBackup: withBackup);
        server.entitlements = [expired];
        await pump(tester);
        await waitFor(tester, lapsedNote);
        for (final w in tester.widgetList<Text>(find.byType(Text))) {
          final t = w.data ?? '';
          expect(t, isNot(contains('are deleted')), reason: t);
          expect(t, isNot(contains('were deleted')), reason: t);
          expect(t, isNot(contains('will be deleted')), reason: t);
          expect(t, isNot(contains('can be deleted')), reason: t);
        }
        await tester.pumpWidget(const SizedBox());
        store = MemorySecureStore();
      }
    });

    testWidgets('never subscribed: nothing about deleted backups',
        (tester) async {
      await account('none', withBackup: false);
      await pump(tester);
      await waitFor(tester, monthly);
      expect(lapsedNote, findsNothing);
      expect(find.textContaining('deleted'), findsNothing);
      expect(find.textContaining('no cloud backups in this account'),
          findsNothing);
      expect(find.textContaining('Restore access'), findsNothing);
    });

    testWidgets(
        'the list cannot be fetched: the subscribe step all the same, '
        'and no claim either way', (tester) async {
      await account('none', withBackup: false);
      server.entitlements = [expired];
      server.failListBackups = true;
      await pump(tester);
      await waitFor(tester, monthly);
      expect(lapsedNote, findsNothing);
      expect(find.byKey(const ValueKey('cloud-account-menu')), findsOneWidget);
    });

    testWidgets('fits at 320 px with 2x text, with a backup left',
        (tester) async {
      await account('none');
      server.entitlements = [expired];
      await pump(tester, size: const Size(320, 568), textScale: 2);
      await waitFor(tester, deleteA);
      expect(lapsedNote, findsOneWidget);
      expectFits(tester);
    });
  });
}
