import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import 'package:pos_app/core/database/app_database.dart' show AppDatabase;
import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/features/backup/data/snapshot_providers.dart';
import 'package:pos_app/features/backup/data/temp_files.dart';
import 'package:pos_app/features/cloud_backup/config.dart';
import 'package:pos_app/features/cloud_backup/crypto/envelope.dart';
import 'package:pos_app/features/cloud_backup/crypto/kdf.dart';
import 'package:pos_app/features/cloud_backup/data/billing.dart';
import 'package:pos_app/features/cloud_backup/data/secure_store.dart';
import 'package:pos_app/features/cloud_backup/data/supabase_lite.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_controller.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_status.dart';
import 'package:pos_app/features/cloud_backup/state/purchase_sync.dart';

/// Tests only: the store the factory reset and Start fresh erase (they run
/// without the app's providers). The app uses the Keychain.
@visibleForTesting
CloudSecureStore? debugCloudSecureStore;

CloudSecureStore get cloudSecureStore =>
    debugCloudSecureStore ?? const KeychainStore();

/// How many [CloudController]s were ever made: the zero-network tests
/// check that switching the feature off (or Android) makes none.
@visibleForTesting
int debugCloudControllersCreated = 0;

/// `<temp>/openpos_share/cloud_backup`.
Future<Directory> cloudWorkDir() async =>
    Directory(p.join((await shareTempDir()).path, kCloudWorkFolder));

/// Tests only: the project to talk to (the app uses the build-time one).
@visibleForTesting
CloudConfig? debugCloudConfig;

final cloudConfigProvider =
    Provider<CloudConfig>((_) => debugCloudConfig ?? const CloudConfig());

/// The `http` client the controller uses. Its socket client is made at the
/// first request, not before: showing the cloud UI opens nothing.
final cloudHttpClientProvider = Provider.autoDispose<http.Client>((ref) {
  final c = LazyHttpClient(http.Client.new);
  ref.onDispose(c.close);
  return c;
});

/// Makes the real client on the first request.
class LazyHttpClient extends http.BaseClient {
  LazyHttpClient(this._make);
  final http.Client Function() _make;
  http.Client? _inner;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      (_inner ??= _make()).send(request);

  @override
  void close() => _inner?.close();
}

final cloudWorkDirProvider =
    Provider<Future<Directory> Function()>((_) => cloudWorkDir);

final cloudSecureStoreProvider =
    Provider<CloudSecureStore>((_) => cloudSecureStore);

final cloudBillingFactoryProvider =
    Provider<BillingService Function()>((_) => StoreKitBilling.new);

final cloudKeyManagerProvider =
    Provider<KeyManager>((_) => const KeyManager(kdf: IsolateKdf()));

final cloudKdfParamsProvider = Provider<KdfParams>((_) => KdfParams.standard);

/// Writes a full Open POS backup (with receipt photos, like "Back up
/// everything") into a folder: the app's existing snapshot code.
final cloudSnapshotProvider = Provider<Future<File> Function(Directory)>(
    (ref) => (dir) =>
        ref.read(snapshotCoordinatorProvider).create(dir, includePhotos: true));

/// The local status cache (settings box): no Keychain, no network.
final cloudStatusCacheProvider = Provider<CloudStatusCache>(
    (ref) => CloudStatusCache(ref.watch(settingsBoxProvider)));

/// The one upload slot, shared by every way to start a backup.
final cloudUploadStateProvider =
    ChangeNotifierProvider<CloudUploadState>((_) => CloudUploadState());

/// The one thin client (one session) the controller and the purchase sync
/// share. Made only when one of them is.
final cloudApiProvider = Provider.autoDispose<SupabaseLite>((ref) {
  final settings = ref.read(settingsBoxProvider);
  return SupabaseLite(
    config: ref.watch(cloudConfigProvider),
    client: ref.watch(cloudHttpClientProvider),
    store: ref.watch(cloudSecureStoreProvider),
    storeOwned: () => settings.get(kCloudKeychainOwnedKey) == true,
  );
});

/// Sends the device's subscription to verify-purchase (app start, store
/// updates, Restore purchases). Lives while Cloud backup is on: the app's
/// host widget watches it (see cloud_backup_entry.dart).
final cloudPurchaseSyncProvider =
    Provider.autoDispose<CloudPurchaseSync>((ref) {
  final settings = ref.read(settingsBoxProvider);
  final s = CloudPurchaseSync(
    api: ref.watch(cloudApiProvider),
    billingFactory: ref.read(cloudBillingFactoryProvider),
    lastVerifiedAt: () =>
        DateTime.tryParse('${settings.get(kCloudLastVerifyKey)}'),
    markVerified: (at) =>
        settings.put(kCloudLastVerifyKey, at.toUtc().toIso8601String()),
    status: ref.read(cloudStatusCacheProvider),
  );
  ref.onDispose(s.dispose);
  return s;
});

/// Runs the app-start check once per sync (watched by the host widget).
final cloudAppStartCheckProvider = FutureProvider.autoDispose<void>(
    (ref) => ref.watch(cloudPurchaseSyncProvider).start());

/// The Cloud backup controller: made the first time the cloud UI is built
/// (only with the feature on), dropped when no cloud UI is left.
final cloudControllerProvider =
    ChangeNotifierProvider.autoDispose<CloudController>((ref) {
  debugCloudControllersCreated++;
  final settings = ref.read(settingsBoxProvider);
  final store = ref.read(cloudSecureStoreProvider);
  final c = CloudController(
    api: ref.watch(cloudApiProvider),
    store: store,
    sync: ref.watch(cloudPurchaseSyncProvider),
    workDir: ref.read(cloudWorkDirProvider),
    makeSnapshot: ref.read(cloudSnapshotProvider),
    keychainOwned: () => settings.get(kCloudKeychainOwnedKey) == true,
    markKeychainOwned: () => settings.put(kCloudKeychainOwnedKey, true),
    status: ref.read(cloudStatusCacheProvider),
    uploadState: ref.read(cloudUploadStateProvider),
    schemaVersion: AppDatabase.currentSchemaVersion,
    keys: ref.read(cloudKeyManagerProvider),
    kdfParams: ref.read(cloudKdfParamsProvider),
  );
  unawaited(c.ready);
  return c;
});

/// Back up now, from anywhere (the sales-screen icon; a scheduled backup
/// would call the same): claims the one upload slot at once, so extra taps
/// are ignored, then runs the controller's upload. Returns null when it
/// was ignored, else the controller's error (null = backed up).
Future<({bool ran, String? error})> runCloudBackup(
    ProviderContainer container) async {
  final slot = container.read(cloudUploadStateProvider);
  if (!slot.tryBegin()) return (ran: false, error: null);
  final sub = container.listen(cloudControllerProvider, (_, __) {});
  try {
    final c = sub.read();
    await c.ready;
    final ok = await c.backUpNow(claimed: true);
    return (ran: true, error: ok ? null : (c.error ?? kCloudReasonFailed));
  } catch (_) {
    slot.end();
    return (ran: true, error: kCloudReasonFailed);
  } finally {
    sub.close();
  }
}
