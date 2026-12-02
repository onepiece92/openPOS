import 'package:drift/drift.dart';

import 'package:pos_app/core/database/app_database.dart';

/// `PRAGMA application_id` of a database whose `product_taxes` rows are real
/// per-product tax overrides the cart reads ("OPOS" in ASCII). Versions up
/// to 1.2.0 never set it (0).
///
/// The mark lives in the database file's own header, so it goes wherever
/// the data goes: `VACUUM` and `VACUUM INTO` (backups, the reset's compact)
/// copy it, a restore puts the backup's file — and its mark — in place,
/// a factory reset's erase keeps the file, and "Start fresh" (the
/// open-failure screen) recreates the database through `onCreate`, so it
/// is born marked. Settings can be wiped
/// (factory reset, "Start my real shop") or swapped (restore) without
/// changing the answer. No schema change: `user_version` is untouched.
const kProductTaxesLiveAppId = 0x4F504F53;

/// Whether [db]'s `product_taxes` rows are live (see [kProductTaxesLiveAppId]).
Future<bool> productTaxesLive(DatabaseConnectionUser db) async {
  final row = await db.customSelect('PRAGMA application_id').getSingle();
  return row.data.values.single == kProductTaxesLiveAppId;
}

/// Marks [db] live. Only where its `product_taxes` rows are known to be
/// real: a new database (`onCreate`), an erased one (factory reset), or
/// right after [clearDeadProductTaxesOnce] emptied the table.
Future<void> markProductTaxesLive(DatabaseConnectionUser db) =>
    db.customStatement('PRAGMA application_id = $kProductTaxesLiveAppId');

/// One-time cleanup. Versions up to 1.2.0 wrote `product_taxes` rows from
/// the products CSV "Tax Rates" column but the cart never read them; now
/// that it does, those dead rows would silently add tax. A database not yet
/// marked live (one 1.2.0 or earlier wrote: an upgrade, or a restored old
/// backup) has every row deleted and is marked, in one transaction. Every
/// database this version creates or erases is born marked, so a shop's own
/// rates are never taken.
///
/// Run before the cart can read the table: on launch and on the reopen
/// after a restore.
Future<void> clearDeadProductTaxesOnce(AppDatabase db) async {
  if (await productTaxesLive(db)) return;
  await db.transaction(() async {
    await db.customStatement('DELETE FROM product_taxes');
    await markProductTaxesLive(db);
  });
}
