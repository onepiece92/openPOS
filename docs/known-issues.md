# Known issues

Defects that are recorded but not yet fixed, each with the test that proves it.

## D5: Top products ex-VAT split with mixed included and added-on VAT

Top products ex-VAT split misallocates price-included VAT when one sale mixes included and added-on rates; total unaffected; fix with per-line included-tax column in schema v17 (with per-item refunds).

- Where: `OrdersDao.topSellingProductsForPeriod` (`lib/core/database/daos/orders_dao.dart`) shares the order's included VAT over every line by that line's share of all line tax, added-on tax included.
- Example: one sale of product A at 113 with only 13% included and product B at 100 with only 10% added on. Expected A 100.00 and B 100.00. Actual A 105.65 and B 94.35.
- Proof: `test/core/database/top_products_mixed_vat_test.dart`, skipped with `known issue D5, fixed in schema v17`. Remove the skip when the fix lands.

## C1: Cloud backup: the server chooses which genuine backup to offer

The server can choose which genuine backup to offer, and can withhold or delete backups.

- Why: backups are end-to-end encrypted, so the server cannot read or forge one, but it decides what `list-backups` returns and which object it serves. Format v2 (M2) binds every file to its account and backup id, so a file served under another backup's id is refused (`BackupMismatchException`). The sealed date and device are shown in the final restore confirmation, which warns and defaults to Cancel when the sealed date is not within listed − 2 h to listed + 10 min.
- Partial defence: when this device's last cloud backup is newer than every listed backup, the list and the first restore dialog say "Newer backups from this device are missing from the list." Deleting this device's newest backup by hand shows the same note.
- Proof: `test/features/cloud_backup/cloud_controller_test.dart`, group "M2: a restore gets the backup that was chosen".

## C2: Cloud backup: a new or reinstalled device has no history to compare

On a new or reinstalled device there is no local backup history, so an old backup offered as the latest is caught only by the date shown in the restore confirmation.

- Why: the missing-backups note needs this device's own last backup time, which a new or reinstalled device does not have.
- Proof: "an older backup re-listed under its own id with a fresh date: dateMismatch" in `test/features/cloud_backup/cloud_controller_test.dart` (no note, only the date warning).
