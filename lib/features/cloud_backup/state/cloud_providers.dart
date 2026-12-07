import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart' show LaunchMode, launchUrl;

import 'package:pos_app/core/database/app_database.dart' show AppDatabase;
import 'package:pos_app/core/providers/database_provider.dart';
import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/features/backup/data/snapshot_providers.dart';
import 'package:pos_app/features/backup/data/temp_files.dart';
import 'package:pos_app/features/cloud_backup/config.dart';
import 'package:pos_app/features/cloud_backup/data/apple_sign_in.dart';
import 'package:pos_app/features/cloud_backup/data/background_tasks.dart';
import 'package:pos_app/features/cloud_backup/data/billing.dart';
import 'package:pos_app/features/cloud_backup/data/secure_store.dart';
import 'package:pos_app/features/cloud_backup/data/supabase_lite.dart';
import 'package:pos_app/features/cloud_backup/state/auto_backup.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_controller.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_device.dart';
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

/// The system Sign in with Apple sheet (tests override it). Nothing is
/// asked of Apple until the user taps Sign in with Apple.
final cloudAppleSignInProvider =
    Provider<AppleSignIn>((_) => const PluginAppleSignIn());

/// Writes a full Open POS backup (with receipt photos, like "Back up
/// everything") into a folder: the app's existing snapshot code, so a
/// cloud backup is the same zip as one made on the device. The device's
/// name goes into the zip's manifest.
final cloudSnapshotProvider =
    Provider<Future<File> Function(Directory, String)>((ref) => (dir, device) =>
        ref
            .read(snapshotCoordinatorProvider)
            .create(dir, includePhotos: true, deviceName: device));

/// The same without receipt photos, for a backup over 250 MB. Null: the
/// one above (tests).
final cloudSnapshotNoPhotosProvider =
    Provider<Future<File> Function(Directory, String)?>((ref) =>
        (dir, device) => ref
            .read(snapshotCoordinatorProvider)
            .create(dir, includePhotos: false, deviceName: device));

/// Reads a downloaded backup's own manifest (the app's snapshot code).
final cloudInspectZipProvider =
    Provider<Future<CloudZipInfo> Function(File)>((ref) => (zip) async {
          final m = await ref.read(snapshotCoordinatorProvider).inspect(zip);
          return (
            schemaVersion: m.schemaVersion,
            madeAt: m.madeAt.toLocal(),
            deviceName: m.deviceName,
          );
        });

/// This install's id and name.
final cloudDeviceProvider =
    Provider<CloudDevice>((ref) => CloudDevice(ref.watch(settingsBoxProvider)));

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

/// Apple's own page for managing subscriptions (see, change, cancel).
final kCloudManageSubscriptionUri =
    Uri.parse('https://apps.apple.com/account/subscriptions');

/// The pages linked beside the plans.
final kCloudTermsUri =
    Uri.parse('https://onepiece92.github.io/openPOS/terms.html');
final kCloudPrivacyUri =
    Uri.parse('https://onepiece92.github.io/openPOS/privacy.html');

/// Hands a link to another app (the App Store or the browser). Used only
/// for [kCloudManageSubscriptionUri], [kCloudTermsUri] and
/// [kCloudPrivacyUri], and only when the user taps that link. Overridden
/// in tests to capture the link.
final cloudLinkLauncherProvider = Provider<Future<bool> Function(Uri)>(
    (_) => (uri) => launchUrl(uri, mode: LaunchMode.externalApplication));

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
    makeSnapshotNoPhotos: ref.read(cloudSnapshotNoPhotosProvider),
    inspectZip: ref.read(cloudInspectZipProvider),
    device: ref.read(cloudDeviceProvider),
    keychainOwned: () => settings.get(kCloudKeychainOwnedKey) == true,
    markKeychainOwned: () => settings.put(kCloudKeychainOwnedKey, true),
    status: ref.read(cloudStatusCacheProvider),
    uploadState: ref.read(cloudUploadStateProvider),
    schemaVersion: AppDatabase.currentSchemaVersion,
    isSampleShop: () => ref.read(settingsProvider).sampleShop != null,
    apple: ref.read(cloudAppleSignInProvider),
  );
  unawaited(c.ready);
  return c;
});

/// Back up now, from anywhere (the sales-screen icon): claims the one
/// upload slot at once, so extra taps are ignored, then runs the
/// controller's upload. `ran` is false when it was ignored; `error` is the
/// controller's error (null = backed up).
Future<({bool ran, String? error})> runCloudBackup(
    ProviderContainer container) async {
  // The sample shop is never uploaded: refused before anything starts.
  if (container.read(settingsProvider).sampleShop != null) {
    return (ran: true, error: kCloudSampleShop);
  }
  final r = await runSharedUpload(
    slot: container.read(cloudUploadStateProvider),
    existed: container.exists(cloudControllerProvider),
    listen: () => container.listen(cloudControllerProvider, (_, __) {}),
  );
  return (ran: r.outcome != CloudRunOutcome.ignored, error: r.error);
}

/// How long an automatic backup waits for the server's first answer
/// before it counts as "no internet".
const kAutoBackupReplyTimeout = Duration(seconds: 20);

/// THE upload, for every caller: takes the one slot (or returns
/// [CloudRunOutcome.ignored]), makes sure the controller has started, and
/// runs [CloudController.backUpNow]. [automatic]: the account must be
/// ready (signed in, subscribed) as the server sees it right
/// now, or nothing is uploaded; a slow or missing connection gives up
/// after [kAutoBackupReplyTimeout].
Future<({CloudRunOutcome outcome, String? error})> runSharedUpload({
  required CloudUploadState slot,
  required bool existed,
  required ProviderSubscription<CloudController> Function() listen,
  bool automatic = false,
}) async {
  if (!slot.tryBegin()) return (outcome: CloudRunOutcome.ignored, error: null);
  var handedOver = false;
  ProviderSubscription<CloudController>? sub;
  CloudController? c;
  try {
    sub = listen();
    c = sub.read();
    if (!automatic) {
      await c.ready;
    } else {
      await c.ready.timeout(kAutoBackupReplyTimeout);
      // A restore download (or a sign-in step) is under way: not now.
      if (c.busy) return (outcome: CloudRunOutcome.ignored, error: null);
      // An older controller may hold an old answer: ask again.
      if (existed && c.stage != CloudStage.ready) {
        await c.refresh().timeout(kAutoBackupReplyTimeout);
      }
      if (c.stage == CloudStage.unreachable) {
        final offline = c.error == kCloudOffline;
        await c.status
            ?.failed(offline ? kCloudReasonOffline : kCloudReasonFailed);
        return (
          outcome: offline ? CloudRunOutcome.offline : CloudRunOutcome.failed,
          error: c.error,
        );
      }
      if (c.stage != CloudStage.ready || !c.access.canUpload) {
        return (outcome: CloudRunOutcome.notReady, error: null);
      }
    }
    handedOver = true;
    final ok =
        await c.backUpNow(claimed: true, kind: automatic ? 'auto' : 'manual');
    if (ok) return (outcome: CloudRunOutcome.backedUp, error: null);
    final err = c.error ?? kCloudReasonFailed;
    return (
      outcome: err == kCloudOffline
          ? CloudRunOutcome.offline
          : CloudRunOutcome.failed,
      error: err,
    );
  } on TimeoutException {
    await c?.status?.failed(kCloudReasonOffline);
    return (outcome: CloudRunOutcome.offline, error: kCloudOffline);
  } catch (_) {
    return (outcome: CloudRunOutcome.failed, error: kCloudReasonFailed);
  } finally {
    if (!handedOver) slot.end();
    sub?.close();
  }
}

/// A saved sign-in on this device: one Keychain read, no network.
/// Nothing else is needed to back up (there is no key).
Future<bool> cloudSignedInOnDevice(CloudSecureStore store, bool owned) async {
  if (!owned) return false;
  try {
    return await store.read(CloudSecrets.session) != null;
  } catch (_) {
    return false;
  }
}

/// Tests only: the iOS background task (the app uses the method channel).
@visibleForTesting
CloudBackgroundScheduler? debugCloudBackgroundScheduler;

CloudBackgroundScheduler get cloudBackgroundScheduler =>
    debugCloudBackgroundScheduler ?? const IosBackgroundScheduler();

final cloudBackgroundSchedulerProvider =
    Provider<CloudBackgroundScheduler>((_) => cloudBackgroundScheduler);

final cloudClockProvider = Provider<DateTime Function()>((_) => DateTime.now);

/// Automatic backup. Kept alive by the app's host widget while Cloud
/// backup is on (see cloud_backup_entry.dart); never made otherwise.
final cloudAutoBackupProvider = Provider.autoDispose<AutoCloudBackup>((ref) {
  final settings = ref.read(settingsBoxProvider);
  final slot = ref.read(cloudUploadStateProvider);
  final store = ref.read(cloudSecureStoreProvider);
  return AutoCloudBackup(
    isOn: () => ref.read(featureOnProvider(Feature.cloudBackup)),
    status: ref.read(cloudStatusCacheProvider),
    schedule: AutoBackupSchedule(settings),
    isUploading: () => slot.running,
    signedIn: () => cloudSignedInOnDevice(
        store, settings.get(kCloudKeychainOwnedKey) == true),
    run: () async => (await runSharedUpload(
      slot: slot,
      existed: ref.exists(cloudControllerProvider),
      listen: () => ref.listen(cloudControllerProvider, (_, __) {}),
      automatic: true,
    ))
        .outcome,
    background: ref.read(cloudBackgroundSchedulerProvider),
    shopIsEmpty: ref.read(cloudShopIsEmptyProvider),
    now: ref.read(cloudClockProvider),
  );
});

/// Nothing of the user's to back up: no orders and no products in the
/// shop (one local query), or the sample shop is loaded (practice data:
/// an automatic upload of it would bury the real shop's cloud backups).
final cloudShopIsEmptyProvider = Provider<Future<bool> Function()>((ref) {
  return () async {
    if (ref.read(settingsProvider).sampleShop != null) return true;
    try {
      final row = await ref
          .read(databaseProvider)
          .customSelect('SELECT (SELECT COUNT(*) FROM orders) + '
              '(SELECT COUNT(*) FROM products) AS n')
          .getSingle();
      return row.read<int>('n') == 0;
    } catch (_) {
      return true; // unreadable: do not upload it
    }
  };
});
