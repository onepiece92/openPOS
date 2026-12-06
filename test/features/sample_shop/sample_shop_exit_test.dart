import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:path/path.dart' as p;

import 'package:pos_app/core/app_version.dart';
import 'package:pos_app/core/database/app_database.dart';
import 'package:pos_app/core/providers/database_provider.dart';
import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/core/whats_new/release_notes.dart';
import 'package:pos_app/features/backup/data/snapshot_providers.dart';
import 'package:pos_app/features/onboarding/data/country_repository.dart';
import 'package:pos_app/features/sample_shop/data/sample_shop_data.dart';
import 'package:pos_app/features/sample_shop/data/sample_shop_loader.dart';
import 'package:pos_app/features/settings/data/factory_reset.dart';

import '../../_support/sales.dart';
import '../../_support/test_db.dart';

/// "Start my real shop": the factory reset marked as a sample exit, and
/// what a kill at each point leaves.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized(); // rootBundle: country data
  late Directory docs;
  late Box<dynamic> settings;
  late Box<dynamic> held;
  late Box<dynamic> usage;
  late AppDatabase db;
  late Directory backups;

  setUp(() async {
    docs = Directory.systemTemp.createTempSync('pos_sample_exit_');
    Hive.init(docs.path);
    settings = await Hive.openBox<dynamic>('settings');
    held = await Hive.openBox<dynamic>('held_orders');
    usage = await Hive.openBox<dynamic>('usage');
    db = openInMemoryDatabase();
    backups = Directory(p.join(docs.path, 'backups'));
    File(p.join(backups.path, 'auto', 'a.zip'))
      ..createSync(recursive: true)
      ..writeAsBytesSync([1]);
  });
  tearDown(() async {
    await db.close();
    await Hive.close();
    docs.deleteSync(recursive: true);
  });

  Future<void> loadSample(String code) async {
    final c = ProviderContainer(overrides: [
      settingsBoxProvider.overrideWithValue(settings),
      databaseProvider.overrideWithValue(db),
    ]);
    addTearDown(c.dispose);
    await loadSampleShop(
      db: db,
      settings: c.read(settingsProvider.notifier),
      box: settings,
      shop: sampleShopFor(code)!,
      country: (await CountryRepository.load()).firstWhere((x) => x.code == code),
      heldOrders: held,
    );
    // A shop on this version: What's new already handled.
    expect(settings.get(kWhatsNewSeenKey), kAppVersion);
    await settings.put(kAutoBackupLastAt, '2026-11-20T10:00:00.000');
    await usage.put('disclosure_shown', true);
  }

  Future<FactoryResetOutcome> exit(String code,
          {FactoryResetStepHook? afterStep}) =>
      runFactoryReset(
        settings: settings,
        eraseDatabase: db.eraseAllData,
        releaseDatabase: () async {},
        heldOrders: held,
        usage: () async => usage,
        receipts: () async => Directory(p.join(docs.path, 'receipts')),
        backups: () async => backups,
        sampleExit: code,
        afterStep: afterStep,
      );

  Future<PendingFactoryReset> launch() => finishPendingFactoryReset(
        settings: settings,
        databaseHasUserData: () => hasShopData(db),
        eraseDatabase: db.eraseAllData,
        heldOrders: held,
        usage: () async => usage,
        receipts: () async => Directory(p.join(docs.path, 'receipts')),
        backups: () async => backups,
      );

  /// A finished exit: an empty shop, setup again with the country hint,
  /// What's new as seen, the backups and their clock kept.
  Future<void> expectClean(String code) async {
    expect(await hasShopData(db), isFalse);
    expect(await db.select(db.auditLog).get(), isEmpty);
    expect(settings.containsKey(kSampleShopKey), isFalse);
    expect(settings.containsKey(kFactoryResetPendingKey), isFalse);
    expect(settings.get(kOnboardingCompleteKey), isNull);
    expect(settings.get(kBusinessName), isNull);
    expect(sampleExitCountry(settings), code);
    expect(settings.get(kWhatsNewSeenKey), kAppVersion);
    expect(settings.get(kAutoBackupLastAt), isNotNull);
    expect(usage.isEmpty, isTrue);
    expect(File(p.join(backups.path, 'auto', 'a.zip')).existsSync(), isTrue,
        reason: 'the backups are kept');
    // What's new is not shown again once the real shop is set up.
    expect(
        planWhatsNew(
          current: kAppVersion,
          lastSeen: settings.get(kWhatsNewSeenKey) as String?,
          onboarded: true,
          switchOn: true,
        ).show,
        isEmpty);
  }

  test('erases the sample, keeps the backups and What\'s new, leaves the '
      'country for setup', () async {
    await loadSample('KE');
    expect(await exit('KE'), FactoryResetOutcome.done);
    await expectClean('KE');
  });

  test('an ordinary factory reset keeps none of that', () async {
    await loadSample('KE');
    await settings.put(kSampleShopExitKey, 'KE'); // a stale hint
    expect(
        await runFactoryReset(
          settings: settings,
          eraseDatabase: db.eraseAllData,
          releaseDatabase: () async {},
          heldOrders: held,
          usage: () async => usage,
          receipts: () async => Directory(p.join(docs.path, 'receipts')),
        ),
        FactoryResetOutcome.done);
    expect(settings.containsKey(kSampleShopExitKey), isFalse);
    expect(settings.containsKey(kWhatsNewSeenKey), isFalse);
  });

  for (final step in FactoryResetStep.values) {
    test('killed after ${step.name}: the next launch finishes it, clean',
        () async {
      await loadSample('NP');
      // Before the database erase the "kill" escapes; after it the reset
      // reports incomplete. Either way no more of it runs.
      try {
        await exit('NP', afterStep: (s) {
          if (s == step) throw StateError('killed');
        });
      } on StateError catch (_) {}
      // Killed after the last step: nothing is left pending.
      expect(
          await launch(),
          step == FactoryResetStep.settingsCleared
              ? PendingFactoryReset.none
              : PendingFactoryReset.finished);
      await expectClean('NP');
    });
  }

  test('killed between the flag and the erase (a hard kill): the sample data '
      'is still there, and the launch finishes it without asking', () async {
    await loadSample('US');
    // What a kill right after the flag's flush leaves on disk.
    await markFactoryResetPending(settings, sampleExit: 'US');
    expect(isSampleShopExit(settings), isTrue);
    expect(await hasShopData(db), isTrue);
    expect(await launch(), PendingFactoryReset.finished);
    await expectClean('US');
  });

  test('killed mid-erase: the database half erased is rolled back or done; '
      'either way the launch ends clean', () async {
    await loadSample('PH');
    await markFactoryResetPending(settings, sampleExit: 'PH');
    // Rolled back (a kill inside the erase transaction): still sample data.
    await expectLater(
        db.transaction(() async {
          await db.delete(db.orderItems).go();
          throw StateError('killed');
        }),
        throwsStateError);
    expect(await launch(), PendingFactoryReset.finished);
    await expectClean('PH');
  });

  test('a pending ordinary reset on real data still asks', () async {
    await seedProduct(db, sku: 'MINE');
    await markFactoryResetPending(settings);
    expect(isSampleShopExit(settings), isFalse);
    expect(await launch(), PendingFactoryReset.askUser);
    expect(await hasShopData(db), isTrue);
  });

  test('an exit marker without the sample flag is not a sample exit',
      () async {
    await seedProduct(db, sku: 'MINE');
    await settings.putAll(
        {kFactoryResetPendingKey: true, kSampleShopExitKey: 'US'});
    expect(isSampleShopExit(settings), isFalse);
    expect(await launch(), PendingFactoryReset.askUser);
  });

  test('a new ordinary reset drops a stale exit marker in its first write',
      () async {
    await settings.put(kSampleShopExitKey, 'US');
    await markFactoryResetPending(settings);
    expect(settings.containsKey(kSampleShopExitKey), isFalse);
  });

  test('"Keep my data" (the flag cleared) clears the exit marker too: the '
      'sample shop stays', () async {
    await loadSample('IN');
    await markFactoryResetPending(settings, sampleExit: 'IN');
    expect(await clearFactoryResetPendingConfirmed(settings), isTrue);
    expect(settings.containsKey(kSampleShopExitKey), isFalse);
    expect(settings.get(kSampleShopKey), 'IN');
  });
}
