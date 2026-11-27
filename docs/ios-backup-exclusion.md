# iOS / iPadOS: app data is excluded from backups

Android opts out in its manifest (`allowBackup=false` plus
`data_extraction_rules`). On iOS/iPadOS the app marks its data with
`URLResourceValues.isExcludedFromBackup = true`, so it stays out of iCloud
and computer (Finder/iTunes) device backups. Keep your own copy with the
app's backup feature.

- Dart: `lib/core/platform/backup_exclusion.dart` (no-op off iOS; macOS
  unchanged). Native: `registerBackupExclusion` in
  `ios/Runner/AppDelegate.swift`, channel `com.openpos/backup_exclusion`.
- Marked: `pos_database.db`, `-wal`, `-shm`, each Hive box file and lock
  (`settings`, `held_orders`, `usage`), `receipts/`, `backups/`.
- Called: every launch after the first database query (off the first frame),
  after a restore, and after Start fresh (a replaced file loses the flag).
  Files that do not exist yet are skipped and picked up at the next call.

## Verify on a device

The flag is stored on each file as the extended attribute
`com.apple.MobileBackup` with value `1`.

1. Run the app on the iPhone/iPad (or a Simulator), finish onboarding, make
   a sale, create a backup, wait a few seconds.
2. Simulator: `xcrun simctl get_app_container booted <bundle id> data`, then
   `xattr -l <that path>/Documents/pos_database.db` (and `-wal`, `-shm`,
   `settings.hive`, `receipts`, `backups`). Each should list
   `com.apple.MobileBackup: 1`.
3. Device: Xcode > Window > Devices and Simulators > the app > ... >
   Download Container, then run the same `xattr -l` on files under
   `AppData/Documents` inside the `.xcappdata` bundle.
4. Without Xcode: Settings > [your name] > iCloud > Manage Account Storage >
   Backups > this device: Open POS should show no (or a tiny) size after the
   next iCloud backup runs.
5. Repeat after restoring a backup and after Start fresh; the new files
   should carry the attribute again.
