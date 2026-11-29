import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'package:pos_app/core/database/app_database.dart';
import 'package:pos_app/core/database/product_taxes_live.dart';

void main() {
  late Directory dir;
  late Box<dynamic> settings;
  late AppDatabase db;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('ptl');
    Hive.init(dir.path);
    settings = await Hive.openBox<dynamic>('settings');
    db = AppDatabase(NativeDatabase.memory());
    await db.customStatement('PRAGMA foreign_keys = OFF');
  });

  tearDown(() async {
    await db.close();
    await Hive.close();
    await dir.delete(recursive: true);
  });

  Future<void> addRow(int product, int rate) => db.customStatement(
      'INSERT INTO product_taxes (product_id, tax_rate_id) VALUES (?, ?)',
      [product, rate]);

  Future<int> count() async => (await db
          .customSelect('SELECT COUNT(*) AS n FROM product_taxes')
          .getSingle())
      .read<int>('n');

  test('upgrade: old rows are cleared and the flag is set', () async {
    await addRow(1, 1);
    await addRow(1, 2);
    await clearDeadProductTaxesOnce(db, settings);
    expect(await count(), 0);
    expect(settings.get(kProductTaxesLiveKey), true);
  });

  test('second start keeps rows created after the upgrade', () async {
    await addRow(1, 1);
    await clearDeadProductTaxesOnce(db, settings);
    await addRow(2, 1);
    await clearDeadProductTaxesOnce(db, settings);
    expect(await count(), 1);
  });

  test('fresh install: flag set, rows it creates are kept', () async {
    await clearDeadProductTaxesOnce(db, settings);
    expect(settings.get(kProductTaxesLiveKey), true);
    await addRow(1, 1);
    await clearDeadProductTaxesOnce(db, settings);
    expect(await count(), 1);
  });

  test('restore of a pre-flag backup clears revived rows; a new backup keeps',
      () async {
    // Live app already migrated.
    await clearDeadProductTaxesOnce(db, settings);
    // Restoring an old backup swaps in its settings box (no flag) and DB.
    await addRow(1, 1);
    await settings.delete(kProductTaxesLiveKey);
    await clearDeadProductTaxesOnce(db, settings);
    expect(await count(), 0);
    // A backup made by this version carries the flag: rows survive.
    await addRow(3, 1);
    await clearDeadProductTaxesOnce(db, settings);
    expect(await count(), 1);
  });
}
