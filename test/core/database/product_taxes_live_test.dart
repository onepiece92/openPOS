import 'dart:io';

import 'package:drift/native.dart';
import 'package:drift_dev/api/migrations_native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:path/path.dart' as p;

import 'package:pos_app/core/database/app_database.dart';
import 'package:pos_app/core/database/product_taxes_live.dart';
import 'package:pos_app/features/settings/data/factory_reset.dart';

import '../../_support/sales.dart';
import '../../drift/generated/schema.dart';

/// The one-time cleanup of dead 1.2.0 `product_taxes` rows must run only on
/// data that really comes from 1.2.0 or earlier — never on a shop's own
/// per-product rates after a factory reset, "Start my real shop", or the
/// restore of a backup made after either.
void main() {
  late Directory dir;
  late Box<dynamic> settings;
  late Box<dynamic> held;
  late Box<dynamic> usage;
  final open = <AppDatabase>[];

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('ptl');
    Hive.init(dir.path);
    settings = await Hive.openBox<dynamic>('settings');
    held = await Hive.openBox<dynamic>('held_orders');
    usage = await Hive.openBox<dynamic>('usage');
  });

  tearDown(() async {
    for (final db in open) {
      await db.close();
    }
    open.clear();
    await Hive.close();
    await dir.delete(recursive: true);
  });

  File dbFile([String name = 'pos_database.db']) =>
      File(p.join(dir.path, name));

  /// Opens (or "relaunches" on) [file], like the app does at cold launch.
  Future<AppDatabase> launch(File file) async {
    final db = AppDatabase(NativeDatabase(file));
    open.add(db);
    await db.customSelect('SELECT 1').get();
    return db;
  }

  Future<void> quit(AppDatabase db) async {
    open.remove(db);
    await db.close();
  }

  /// A product with its own 7% rate, as a shop owner sets it up.
  Future<Map<int, List<int>>> giveOwnRate(AppDatabase db, String sku) async {
    final pid = await seedProduct(db, sku: sku);
    final rate = await db.taxDao
        .upsertRate(TaxRatesCompanion.insert(name: 'Reduced', rate: 0.07));
    await db.taxDao.setProductTaxes(pid, [rate]);
    return db.taxDao.getAllProductTaxes();
  }

  /// The reset as the app runs it: the database erase, then every local
  /// store, settings last (only kAutoBackupLastAt survives).
  Future<void> factoryReset(AppDatabase db, {String? sampleExit}) async {
    if (sampleExit != null) {
      await settings.put(kSampleShopExitKey, sampleExit);
    }
    await markFactoryResetPending(settings);
    await db.eraseAllDataAndCompact();
    await eraseLocalStores(
      settings: settings,
      heldOrders: held,
      usage: usage,
      receipts: Directory(p.join(dir.path, 'receipts')),
      eraseCloud: () async {},
    );
  }

  Future<File> vacuumInto(AppDatabase db, String name) async {
    final out = dbFile(name);
    await db.customStatement("VACUUM INTO '${out.path}'");
    return out;
  }

  /// A database exactly as 1.2.0 (schema v16) left it, holding the dead
  /// rows its CSV import wrote: a product with a "Tax Rates" row the cart
  /// never read.
  Future<File> legacyDatabase(String name) async {
    final verifier = SchemaVerifier(GeneratedHelper());
    final schema = await verifier.schemaAt(16);
    final raw = schema.rawDatabase;
    raw.execute(
        "INSERT INTO products (sku, name, price) VALUES ('OLD', 'Old', 5)");
    raw.execute("INSERT INTO tax_rates (name, rate) VALUES ('CSV tax', 0.2)");
    raw.execute(
        'INSERT INTO product_taxes (product_id, tax_rate_id) VALUES (1, 1)');
    final out = dbFile(name);
    raw.execute("VACUUM INTO '${out.path}'");
    raw.dispose();
    return out;
  }

  group('a genuine 1.2.0 database is cleaned once', () {
    test('upgrade: the dead rows go, later rows stay', () async {
      final db = await launch(await legacyDatabase('old.db'));
      expect(await db.taxDao.getAllProductTaxes(), isNotEmpty);
      await clearDeadProductTaxesOnce(db);
      expect(await db.taxDao.getAllProductTaxes(), isEmpty);

      final own = await giveOwnRate(db, 'NEW');
      await clearDeadProductTaxesOnce(db);
      expect(await db.taxDao.getAllProductTaxes(), own);
    });

    test('a 1.2.0 backup restored onto a live device is cleaned', () async {
      // The device is already live (its settings say so too).
      final live = await launch(dbFile());
      await clearDeadProductTaxesOnce(live);
      await quit(live);
      // The restore puts the old file in place.
      final restored = await launch(await legacyDatabase('restored.db'));
      await clearDeadProductTaxesOnce(restored);
      expect(await restored.taxDao.getAllProductTaxes(), isEmpty);
    });
  });

  test('a fresh install is born live and keeps the rates it creates', () async {
    var db = await launch(dbFile());
    expect(await productTaxesLive(db), isTrue);
    await clearDeadProductTaxesOnce(db);
    final own = await giveOwnRate(db, 'A');
    await quit(db);
    db = await launch(dbFile());
    await clearDeadProductTaxesOnce(db);
    expect(await db.taxDao.getAllProductTaxes(), own);
  });

  for (final sampleExit in [null, 'DE']) {
    final what = sampleExit == null ? 'factory reset' : 'Start my real shop';
    test('$what, then own rates: a relaunch keeps them', () async {
      var db = await launch(dbFile());
      await clearDeadProductTaxesOnce(db);
      await giveOwnRate(db, 'BEFORE');
      await factoryReset(db, sampleExit: sampleExit);
      expect(await productTaxesLive(db), isTrue,
          reason: 'the reset leaves the database live');

      // Set up the real shop: products with their own 7%.
      final own = await giveOwnRate(db, 'REAL');
      expect(own, isNotEmpty);
      await quit(db);

      // Next launch.
      db = await launch(dbFile());
      await clearDeadProductTaxesOnce(db);
      expect(await db.taxDao.getAllProductTaxes(), own,
          reason: 'per-product rates must survive the relaunch');
    });

    test('$what, then own rates, then a backup: restoring it keeps them',
        () async {
      final db = await launch(dbFile());
      await clearDeadProductTaxesOnce(db);
      await factoryReset(db, sampleExit: sampleExit);
      final own = await giveOwnRate(db, 'REAL');
      // The backup holds this database and these settings (no flag).
      final backup = await vacuumInto(db, 'backup.db');
      await quit(db);

      // Restored (on this device or another, from a file or the cloud).
      final restored = await launch(backup);
      await clearDeadProductTaxesOnce(restored);
      expect(await restored.taxDao.getAllProductTaxes(), own,
          reason: 'per-product rates must survive the restore');
    });
  }
}
