/// How many days after a subscription ends its cloud backups can still be
/// restored (restore only). After that they may be deleted: not
/// automatically and not on a set day, so no text says when. THE one
/// place the app takes this number from; every string that shows it is
/// built from it.
///
/// The server is the source: `entitlement_access` in the backend's
/// migrations, mirrored by `LAPSE_READ_DAYS` in
/// `supabase/functions/_shared/config.ts`. Owner's policy (2026-12-06):
/// 45 days. Keep the two in step: until the server's own change is live
/// it still ends restore access after 30. While Apple retries a failed
/// payment the clock has not started (up to 60 days more).
///
/// Where the server gives a date (`read_only_until`), the app shows that
/// date and not this number.
const kCloudRestoreOnlyDays = 45;

/// Public client configuration for Cloud backup. Only the project URL and
/// the anon key ever reach the app, and the anon key only at build time
/// (`--dart-define=SUPABASE_ANON_KEY=...`); it is never committed. Row-level
/// security protects the data. There is no service-role key anywhere here.
class CloudConfig {
  const CloudConfig({
    this.supabaseUrl = defaultUrl,
    this.anonKey = defaultAnonKey,
  });

  /// The owner's project `hbpzdspjnnbafwliupgp` (region ap-southeast-1,
  /// Singapore). Override with --dart-define=SUPABASE_URL=... if it moves.
  static const defaultUrl = String.fromEnvironment('SUPABASE_URL',
      defaultValue: 'https://hbpzdspjnnbafwliupgp.supabase.co');

  static const defaultAnonKey =
      String.fromEnvironment('SUPABASE_ANON_KEY', defaultValue: '');

  final String supabaseUrl;
  final String anonKey;

  /// Without an anon key the cloud UI shows "Not configured" and makes no
  /// request at all.
  bool get isConfigured => anonKey.isNotEmpty && supabaseUrl.isNotEmpty;

  /// `https://<ref>.supabase.co` -> `https://<ref>.storage.supabase.co`
  /// (resumable uploads must go to the storage host).
  String get storageHost =>
      supabaseUrl.replaceFirst('.supabase.co', '.storage.supabase.co');

  String get tusEndpoint => '$storageHost/storage/v1/upload/resumable';

  static const bucket = 'backups';

  /// Store products, in the app's subscription group "Cloud Backup".
  /// Prices always come from the store.
  static const monthlyProductId =
      'com.brandbuilder.openpos.cloudbackup.monthly';
  static const yearlyProductId = 'com.brandbuilder.openpos.cloudbackup.yearly';
  static const productIds = {monthlyProductId, yearlyProductId};

  /// Fixed resumable-upload chunk size (Supabase TUS requires 6 MB).
  static const uploadChunkBytes = 6 * 1024 * 1024;

  /// Signed download URLs live this long (seconds).
  static const downloadUrlSeconds = 60;
}
