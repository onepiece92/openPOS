import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:path/path.dart' as p;

import 'package:pos_app/app.dart';
import 'package:pos_app/app_root.dart';
import 'package:pos_app/core/app_version.dart';
import 'package:pos_app/core/database/app_database.dart';
import 'package:pos_app/core/database/connection/native.dart';
import 'package:pos_app/core/database/database_open_errors.dart';
import 'package:pos_app/core/database/product_taxes_live.dart';
import 'package:pos_app/core/providers/database_provider.dart';
import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/features/backup/data/snapshot_providers.dart';
import 'package:pos_app/features/backup/data/snapshot_service.dart';

import '_support/sales.dart';
import 'app_root_retry_test.dart' show pumpUntil;

/// End to end: a real `SnapshotService.create` zip of a real database file,
/// restored through the real `AppRootState.restoreFromErrorScreen` (swap,
/// journal, then `_reopenStores`, which runs `clearDeadProductTaxesOnce`).
/// `_reopenStores` is private, so the restore is driven through the public
/// restore entry on a minimal AppRoot pump, as open_failure_recovery_test
/// does.
void main() {
  late Directory docs;
  const channel = MethodChannel('plugins.flutter.io/path_provider');
  File dbFile() => File(p.join(docs.path, kDatabaseFileName));
  Directory autoDir() => Directory(p.join(docs.path, 'backups', 'auto'));

  setUp(() {
    docs = Directory.systemTemp.createTempSync('pos_ptl_e2e_');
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

  /// Backs up a database holding one product_taxes row, marked or not,
  /// then removes the database so the restore is the only source.
  Future<File> backUp(WidgetTester tester, {required bool marked}) async {
    late File zip;
    await tester.runAsync(() async {
      for (final b in kSnapshotHiveBoxes) {
        await Hive.openBox<dynamic>(b);
      }
      final settings = Hive.box<dynamic>('settings');
      await settings.put(kOnboardingCompleteKey, true);
      await settings.put(kWhatsNewSeenKey, kAppVersion);
      final db = AppDatabase(NativeDatabase(dbFile()));
      final pid = await seedProduct(db, sku: 'TAXED');
      final rate = await db.taxDao
          .upsertRate(TaxRatesCompanion.insert(name: 'Reduced', rate: 0.07));
      await db.taxDao.setProductTaxes(pid, [rate]);
      // A new database is born marked; an unmarked one is what 1.2.0 wrote.
      if (!marked) await db.customStatement('PRAGMA application_id = 0');
      expect(await productTaxesLive(db), marked);
      await db.close();
      await settings.flush();
      zip = await const SnapshotService().create(
        dbFile: dbFile(),
        hiveBoxFiles: snapshotHiveBoxFiles(),
        outDir: autoDir(),
        schemaVersion: AppDatabase.currentSchemaVersion,
        includePhotos: false,
      );
      for (final s in ['', '-wal', '-shm']) {
        final f = File('${dbFile().path}$s');
        if (f.existsSync()) f.deleteSync();
      }
    });
    return zip;
  }

  Future<({int rows, bool live})> restoreAndRead(
      WidgetTester tester, File zip) async {
    await tester.pumpWidget(AppRoot(
        startupDbError: DatabaseMissingError(dbFile().path),
        recoverForRetry: () async => RestoreRecovery.none));
    final state = tester.state<AppRootState>(find.byType(AppRoot));
    await tester.runAsync(() async {
      unawaited(state.restoreFromErrorScreen(zip));
    });
    await pumpUntil(tester, () => find.byType(POSApp).evaluate().isNotEmpty);
    final db = state.containerForTest.read(databaseProvider);
    final out = await tester.runAsync(() async => (
          rows: (await db.taxDao.getAllProductTaxes()).length,
          live: await productTaxesLive(db),
        ));
    await tester.pump(const Duration(seconds: 9));
    await tester.runAsync(() async {
      await tester.pumpWidget(const SizedBox());
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    return out!;
  }

  testWidgets('restoring a backup of a marked database keeps product_taxes',
      (tester) async {
    final zip = await backUp(tester, marked: true);
    final r = await restoreAndRead(tester, zip);
    expect(r.rows, 1);
    expect(r.live, isTrue);
  });

  testWidgets(
      'restoring a backup of an unmarked (1.2.0) database cleans '
      'product_taxes and marks it', (tester) async {
    final zip = await backUp(tester, marked: false);
    final r = await restoreAndRead(tester, zip);
    expect(r.rows, 0);
    expect(r.live, isTrue);
  });
}
