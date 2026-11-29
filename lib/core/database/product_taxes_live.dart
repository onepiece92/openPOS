import 'package:hive_flutter/hive_flutter.dart';

import 'package:pos_app/core/database/app_database.dart';

/// Hive `settings` key: from this version on, `product_taxes` rows are real
/// per-product tax overrides the cart reads.
const kProductTaxesLiveKey = 'product_taxes_live';

/// One-time cleanup. Versions up to 1.2.0 wrote `product_taxes` rows from
/// the products CSV "Tax Rates" column but the cart never read them; now
/// that it does, those dead rows would silently add tax. When the flag is
/// not set (an upgrade, a fresh install, or a restored pre-flag backup,
/// whose settings box carries no flag) every row is deleted and the flag
/// set. Rows created afterwards are kept: the flag is already true.
///
/// Run before the cart can read the table: on launch and on the reopen
/// after a restore. No schema change.
Future<void> clearDeadProductTaxesOnce(
    AppDatabase db, Box<dynamic> settings) async {
  if (settings.get(kProductTaxesLiveKey) == true) return;
  await db.customStatement('DELETE FROM product_taxes');
  await settings.put(kProductTaxesLiveKey, true);
}
