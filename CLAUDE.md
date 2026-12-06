## Offline-first, with one opt-in exception

Open POS works fully offline. Treat this as a hard constraint, not a preference. The **one** exception, approved by the owner on 2026-11-27, is optional paid **Cloud backup** (Supabase). Cloud backup:

- makes **no network call of any kind** until the user turns its Feature switch on and signs in; with the switch off nothing related is initialised, stored or reachable, and it costs nothing;
- is uploaded over an encrypted connection and restored by signing in. Backups are **not encrypted by the app**, so never claim they are (owner decision, 2026-12-06);
- is **backup and restore only**: no sync, no live data, no web dashboard (that is RebuzzPOS);
- is sold only through Apple in-app purchase and Google Play Billing (no hard-coded prices; store prices only);
- keeps every secret out of the repo: only the public anon key, supplied at build time; never a service-role key, database password or store API key.

Everything else stays offline:

- **Never** add other code that makes outbound network calls — no analytics/telemetry/crash reporting, no ads, no remote config, no update checkers, no Firebase, no sync.
- **Never** add packages that fetch resources at runtime — specifically banned: `google_fonts` (use bundled `assets/fonts/JetBrainsMono-*.ttf` via `fontFamily: 'JetBrainsMono'`), `connectivity_plus`, `workmanager` (for sync), Firebase clients. Cloud-backup network code stays in its own module behind its flag and must not be imported elsewhere.
- **Never** re-introduce the deleted sync scaffolding (outbox queue, sync_service, sync_dao, connectivity_provider).
- `INTERNET` (Android) and `com.apple.security.network.client` (macOS) may be added **only** for the build that ships Cloud backup, in the same change that adds it. An **offline build** (no INTERNET, cloud code compiled out) must keep existing and be checked in CI, for F-Droid and the GitHub APK.
- **Allowed network-adjacent code**: `url_launcher` for user-initiated `mailto:`/`tel:`/`sms:`/`https://` links that hand off to native apps.
- If any other feature seems to need network access, call it out explicitly and get the owner's confirmation before wiring it up.

## Database schema changes

Schema is verified by `test/drift/migration_test.dart` (every shipped version → current must equal `createAll()`). When you change any Drift table:

1. Bump `AppDatabase.currentSchemaVersion` and add an `if (from < N)` step in `onUpgrade` using the **Migrator** (`m.addColumn`, `m.createTable`, `m.createIndex`) — not hand-written `ALTER TABLE` strings, so the DDL matches what Drift generates.
2. `dart run build_runner build --delete-conflicting-outputs`
3. `dart run drift_dev schema dump lib/core/database/app_database.dart drift_schemas/`
4. `dart run drift_dev schema generate drift_schemas/ test/drift/generated/`
5. `flutter test test/drift`
