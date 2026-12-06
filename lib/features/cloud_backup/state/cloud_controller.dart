import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import 'package:pos_app/features/cloud_backup/data/apple_sign_in.dart';
import 'package:pos_app/features/cloud_backup/data/models.dart';
import 'package:pos_app/features/cloud_backup/data/secure_store.dart';
import 'package:pos_app/features/cloud_backup/data/supabase_lite.dart';
import 'package:pos_app/features/cloud_backup/data/tus.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_device.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_status.dart';
import 'package:pos_app/features/cloud_backup/state/purchase_sync.dart';

/// Where the signed-in user is in the Cloud backup flow.
enum CloudStage {
  /// Built without SUPABASE_ANON_KEY: nothing can be reached.
  notConfigured,

  /// Reading the saved sign-in (no network yet).
  starting,
  signedOut,

  /// Asking the server what this account may do.
  loading,

  /// No subscription (and nothing to restore).
  subscribe,

  /// Signed in and entitled: Back up now, the list and Restore. There is
  /// no step between signing in and this one.
  ready,

  /// Signed in, but the server could not be reached; [CloudController.error]
  /// says why and Try again calls [CloudController.refresh].
  unreachable,
}

/// Plain messages shown in the cloud UI.
const kCloudOffline =
    "Couldn't reach Cloud backup. Check the connection and try again.";
const kCloudPurchaseUnconfirmed =
    "We couldn't confirm the purchase yet. Try Restore purchases.";
const kCloudNeedsSubscription = 'An active subscription is needed to back up.';

/// Sign in with Apple did not finish (not a cancel).
const kCloudAppleFailed = "Couldn't sign in with Apple. Try again.";

/// Delete account: the Apple sheet was closed. Nothing was sent.
const kCloudNotDeleted = 'Account not deleted.';

/// Delete account: the server still wants a recent sign-in.
const kCloudDeleteNeedsSignIn =
    'For safety, sign in with Apple again, then delete.';

/// Delete account: this session does not know its Apple ID (saved before
/// it was kept). Nothing was sent.
const kCloudDeleteSignInAgain =
    'Sign out and sign in again, then delete your account.';

/// Delete account: the fresh sign-in came back as another account.
/// Nothing was deleted.
const kCloudDeleteNotConfirmed =
    "Couldn't confirm this account. Nothing was deleted.";

/// Delete account: the Apple sheet answered for a different Apple ID.
/// Nothing was sent.
const kCloudOtherAppleId =
    'Use the Apple Account you signed in with to delete this account.';

/// How long the plan buttons stay off after the store's purchase sheet
/// has closed without the store saying how it ended. A purchase, a
/// failure, a cancel or a pending one all end the wait at once.
const kCloudPurchaseSettle = Duration(seconds: 20);

/// "Back up now" while the sample shop is loaded: practice data is never
/// uploaded.
const kCloudSampleShop =
    'This is a sample shop. Cloud backup starts when you start your real shop.';
const kCloudSignInFirst = 'Sign in to back up to the cloud.';
const kCloudRestoreFirstTitle = 'Restore your shop first?';
const kCloudRestoreFirstBody = 'This account already has cloud backups, '
    'and this device has not made or restored one yet. Restore the latest '
    'to bring your shop here, or start backing up this device anyway.';
const kCloudNewerBackup = 'This backup was made by a newer version of Open '
    'POS. Update the app to restore it.';
const kCloudTooLarge = 'This backup is over 250 MB with receipt photos.';
const kCloudNoPhotosNote = 'Backed up without receipt photos (over 250 MB).';
const kCloudStopped = 'The backup was stopped.';
const kCloudDeleteFailed = "Couldn't delete that backup. Try again.";

/// begin-upload answered for a backup id other than the one this device
/// chose. The upload is abandoned.
const kCloudUploadMismatch =
    "Cloud backup answered for a different backup. Nothing was uploaded. "
    'Try again.';

/// This device backed up later than the newest backup the server lists:
/// at least one backup is missing from the list (deleted, or not shown).
const kCloudMissingBackups =
    'Newer backups from this device are missing from the list.';

/// The downloaded file is not the one that was uploaded (its SHA-256
/// differs from the listed one), or it cannot be read as a backup. The
/// SHA-256 is a check for a damaged file and nothing more.
const kCloudDamaged = "This backup is damaged and can't be restored.";

/// A cloud backup from before 2026-12-06 (a test build): it has no
/// SHA-256 in the list and is not a backup zip this app can read.
const kCloudOldBackup = 'This backup was made by a test version of Open '
    "POS and can't be restored. Delete it and back up again.";

/// What a downloaded backup's own manifest says: the Open POS database
/// version, when it was made and (when written) on which device.
typedef CloudZipInfo = ({
  int schemaVersion,
  DateTime madeAt,
  String? deviceName
});

/// A downloaded cloud backup, ready for the app's restore.
class CloudRestore {
  const CloudRestore(this.zip, this.madeAt, this.deviceName, this.dateMismatch);

  /// The Open POS backup zip. Delete it with [CloudController.discard].
  final File zip;

  /// When the backup was made, from the zip's own manifest.
  final DateTime madeAt;

  /// The device that made it, from the manifest; null when the manifest
  /// has none (the list's device is then shown, labelled as such).
  final String? deviceName;

  /// The manifest's date is not the listed one (outside listed − 2 h to
  /// listed + 10 min): the final confirmation warns and defaults to Cancel.
  final bool dateMismatch;
}

/// How far the manifest's date may fall before the listed one (a long
/// upload, the device clock) and after it (clock skew) and still match.
/// Narrow on purpose: an older backup listed with a fresh date must not
/// fit.
const kCloudDateSlackBefore = Duration(hours: 2);
const kCloudDateSlackAfter = Duration(minutes: 10);

/// The largest backup the server takes (250 MiB).
const kCloudMaxBackupBytes = 262144000;

/// The SHA-256 of [f] as 64 lowercase hex characters, read in chunks.
Future<String> sha256OfFile(File f) async =>
    (await sha256.bind(f.openRead()).first).toString();

/// Settings-box key: this install has written Cloud backup items to the
/// Keychain. Keychain items outlive an uninstall on iOS, so a fresh
/// install (no key) erases any it finds before reading them.
const kCloudKeychainOwnedKey = 'cloud_backup_keychain_owned';

/// The working folder for backups on their way up and downloaded ones:
/// `<temp>/openpos_share/cloud_backup`, inside the share folder that the
/// launch sweep and a factory reset already clear, and erased again by
/// [eraseCloudLocalState].
const kCloudWorkFolder = 'cloud_backup';

/// Erases everything Cloud backup keeps on this device: the session, and
/// backup files waiting to upload or just downloaded. Never touches
/// the server (cloud backups are not deleted). Throws if the Keychain
/// could not be cleared.
Future<void> eraseCloudLocalState({
  required CloudSecureStore store,
  required Future<Directory> Function() workDir,
}) async {
  await store.deleteAll();
  try {
    final d = await workDir();
    if (await d.exists()) await d.delete(recursive: true);
  } on FileSystemException {/* swept with the share folder at launch */}
}

/// The Cloud backup state machine. Created only when the Cloud backup
/// feature is on and its UI is shown; it makes no request until [start]
/// finds a saved sign-in or the user signs in.
class CloudController extends ChangeNotifier {
  CloudController({
    required this.api,
    required this.store,
    required this.sync,
    required this.workDir,
    required this.makeSnapshot,
    this.makeSnapshotNoPhotos,
    required this.inspectZip,
    this.device,
    required this.keychainOwned,
    required this.markKeychainOwned,
    this.status,
    CloudUploadState? uploadState,
    required this.schemaVersion,
    this.deviceLabel = 'iPhone or iPad',
    this.maxBackupBytes = kCloudMaxBackupBytes,
    bool Function()? isSampleShop,
    this.apple = const PluginAppleSignIn(),
  })  : isSampleShop = isSampleShop ?? _never,
        uploadState = uploadState ?? CloudUploadState() {
    _syncSub = sync.results.listen(_onVerified);
    _notBoughtSub = sync.notBought.listen((pending) {
      if (pending && !purchasePending) {
        purchasePending = true;
        _notify();
      }
      _purchaseEnded();
    });
  }

  final SupabaseLite api;
  final CloudSecureStore store;

  /// The system Sign in with Apple sheet (faked in tests). Shown only
  /// when the user taps Sign in with Apple or confirms Delete account.
  final AppleSignIn apple;

  /// Store purchases and verify-purchase (shared with the app-start check).
  final CloudPurchaseSync sync;
  final Future<Directory> Function() workDir;

  /// Writes a full Open POS backup zip into the given folder (the app's
  /// existing snapshot code, the same zip as a backup on the device), with
  /// this device's name in its manifest.
  final Future<File> Function(Directory dir, String deviceName) makeSnapshot;

  /// The same without receipt photos (null: [makeSnapshot]).
  final Future<File> Function(Directory dir, String deviceName)?
      makeSnapshotNoPhotos;

  /// Reads a downloaded zip's manifest (the app's snapshot code). Throws
  /// when the file is not an Open POS backup.
  final Future<CloudZipInfo> Function(File zip) inspectZip;

  /// This install's id and name (null in tests: [deviceLabel]).
  final CloudDevice? device;
  final bool Function() keychainOwned;
  final Future<void> Function() markKeychainOwned;

  /// The local status cache the nav item and the sales-screen icon read.
  final CloudStatusCache? status;

  /// The one upload slot, shared with every other way to start a backup.
  final CloudUploadState uploadState;

  /// This app's database schemaVersion: sent with every backup it makes;
  /// a backup with a higher one is never restored.
  final int schemaVersion;
  final String deviceLabel;

  /// The largest backup the server takes.
  final int maxBackupBytes;

  /// The sample shop is loaded: [backUpNow] refuses ([kCloudSampleShop]).
  final bool Function() isSampleShop;
  static bool _never() => false;

  CloudStage stage = CloudStage.starting;
  CloudAccess access = CloudAccess.none;
  List<RemoteBackup> backups = const [];

  /// The account's space, from the last listing.
  int? usedBytes;
  int? quotaBytes;

  /// When restore-only access ends, as the last listing gave it.
  DateTime? _readOnlyUntil;

  /// Lapsed (restore only): when the server stops allowing a restore, or
  /// null when it gave no date or one that is not in the future. The
  /// screen shows it in place of "for a while"; a missing, unreadable or
  /// past date is never shown.
  DateTime? get restoreUntil {
    final t = _readOnlyUntil;
    if (t == null || access != CloudAccess.read) return null;
    return t.isAfter(DateTime.now()) ? t : null;
  }

  /// The account has, or has had, a subscription (the server's own
  /// record, from the last listing). Null: not known.
  bool? hadSubscription;

  /// The last upload was refused: the cloud space is full.
  bool quotaFull = false;

  /// The last manual backup was over 250 MB with receipt photos.
  bool tooLarge = false;

  /// A backup made or restored here this session (when there is no
  /// [status] to remember it).
  bool _history = false;
  List<Plan>? plans;
  String? error;

  /// What a long task is doing ("Making the backup", "Uploading"…) and how
  /// far.
  String? progress;
  double? fraction;
  bool get busy => progress != null || signingIn || purchasing;

  /// A purchase is open: from the tap on a plan until the store or the
  /// server says how it ended (bought and verified, failed, cancelled, or
  /// waiting for approval). The plan buttons are off meanwhile, so a
  /// second tap cannot start a second purchase.
  bool purchasing = false;
  Timer? _settle;

  /// A purchase waits for someone's approval (Ask to Buy): the screen
  /// says so under the plans. Cleared by a verified purchase, a purchase
  /// that fails, and sign-out or account deletion. In memory only: gone
  /// when the app is closed.
  bool purchasePending = false;

  /// Sign in with Apple is under way (the sheet, then the server).
  bool signingIn = false;

  /// Set after the account was deleted, for the one-time note.
  bool accountDeleted = false;

  late final StreamSubscription<VerifyResult> _syncSub;
  late final StreamSubscription<bool> _notBoughtSub;
  bool _disposed = false;

  String? get email => api.email;

  /// Always set: without a [device] (tests) one for this controller.
  String get deviceId =>
      device?.id ?? (_fallbackDeviceId ??= const Uuid().v4());
  String? _fallbackDeviceId;
  String get deviceName => device?.name ?? deviceLabel;

  /// This device has made or restored a cloud backup for this account.
  bool get deviceHasHistory => _history || (status?.deviceHasHistory ?? false);

  /// The account has backups and this device none of its own: automatic
  /// backup waits, and the screen asks "Restore your shop first?".
  bool get needsRestoreChoice => !deviceHasHistory && backups.isNotEmpty;

  /// This device's last upload ([CloudStatusCache.lastBackupAt], when its
  /// snapshot started) is newer than every listed backup: the list is
  /// missing at least one. The server lists a backup only after its
  /// upload, so its date is later than the snapshot's start;
  /// [kCloudDateSlackAfter] allows for the device clock running ahead.
  /// Deleting this device's newest backup by hand also shows it.
  bool get missingNewerBackups {
    final last = status?.lastBackupAt;
    if (last == null) return false;
    final edge = last.subtract(kCloudDateSlackAfter);
    return backups.every((b) => b.createdAt.isBefore(edge));
  }

  Future<void> renameDevice(String name) async {
    await device?.setName(name);
    _notify();
  }

  void _set(CloudStage s, {String? err}) {
    stage = s;
    error = err;
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  /// Reads the saved sign-in (Keychain only); when there is one, asks the
  /// server what the account may do.
  /// [start], run once; await it before acting on the controller.
  Future<void> get ready => _ready ??= start();
  Future<void>? _ready;

  Future<void> start() async {
    if (!api.config.isConfigured) return _set(CloudStage.notConfigured);
    try {
      if (!keychainOwned()) {
        // A reinstall: Keychain items left by an earlier install go first.
        await store.deleteAll();
      }
      // A key a test build of the earlier, encrypted design left in the
      // Keychain is of no use now: removed.
      await store.delete(CloudSecrets.legacyMasterKey);
      final s = await api.loadSession();
      if (s == null) return _set(CloudStage.signedOut);
    } catch (_) {
      return _set(CloudStage.signedOut);
    }
    await refresh();
  }

  // ── sign in ───────────────────────────────────────────────────────────

  /// Shows the Apple sheet, then signs in to Cloud backup with its ID
  /// token. Closing the sheet is not an error: nothing is shown.
  Future<void> signInWithApple() async {
    if (busy) return;
    await _signingIn(() async {
      final cred = await _appleSheet();
      if (cred == null) return;
      await markKeychainOwned();
      await api.signInWithApple(
          idToken: cred.identityToken, rawNonce: cred.rawNonce);
      await refresh();
      // Signed in: the store's subscription (if any) goes to the server,
      // and Transaction.updates are followed from now on.
      unawaited(sync.start());
    });
  }

  /// The Apple sheet's answer, or null when the user closed it.
  Future<AppleCredential?> _appleSheet() async {
    try {
      return await apple.signIn();
    } on AppleSignInCancelled {
      return null;
    }
  }

  /// [_guard] with [signingIn] set throughout: from the Apple sheet until
  /// the server has answered, a second tap does nothing.
  Future<void> _signingIn(Future<void> Function() task) async {
    signingIn = true;
    _notify();
    try {
      await _guard(task);
    } finally {
      signingIn = false;
      _notify();
    }
  }

  /// Decides which step the signed-in user is on: subscribe, or ready.
  /// Signing in is all it takes: there is nothing to set up or unlock.
  Future<void> refresh() async {
    _set(CloudStage.loading);
    try {
      access = await api.myAccess();
      await status?.setAccess(access.name);
      if (!access.canRestore) {
        // The server lists at any access level: whether a subscription
        // ended here, and what is still stored. If the
        // list cannot be had, the subscribe step is shown without it.
        try {
          _takeList(await api.listBackups());
        } catch (_) {
          _forgetList();
        }
        return _set(CloudStage.subscribe);
      }
      _takeList(await api.listBackups());
      _set(CloudStage.ready);
    } on CloudApiException catch (e) {
      if (api.session == null) {
        return _set(CloudStage.signedOut, err: e.message);
      }
      _set(CloudStage.unreachable, err: e.message);
    } catch (_) {
      _set(api.session == null ? CloudStage.signedOut : CloudStage.unreachable,
          err: kCloudOffline);
    }
  }

  // ── subscription ──────────────────────────────────────────────────────

  Future<void> loadPlans() async {
    try {
      plans = await sync.billing.loadPlans();
    } catch (_) {
      plans = const [];
    }
    _notify();
  }

  Future<void> buy(Plan plan) async {
    final uid = api.userId;
    if (uid == null || busy) return;
    purchasing = true;
    _notify();
    var sheetClosed = false;
    await _guard(() async {
      await sync.billing.buy(plan, userId: uid);
      sheetClosed = true;
    });
    // The store could not start it: [error] says so.
    if (!sheetClosed) return _purchaseEnded();
    // The sheet has closed. How it ended comes from the store (a purchase
    // to verify, an error, a cancel, a pending one); if the store says
    // nothing, the buttons come back after [kCloudPurchaseSettle].
    _startSettle();
  }

  /// The store's sheet has closed: the lock ends with what it reports,
  /// or after [kCloudPurchaseSettle] if nothing is reported.
  void _startSettle() {
    if (!purchasing || _disposed) return;
    _settle?.cancel();
    _settle = Timer(kCloudPurchaseSettle, _purchaseEnded);
  }

  void _purchaseEnded() {
    _settle?.cancel();
    _settle = null;
    if (!purchasing) return;
    purchasing = false;
    _notify();
  }

  /// Restore purchases, under the same lock as a purchase: the plan
  /// buttons and Restore purchases are off and progress shows until it
  /// ends, whatever the outcome (verified, nothing found, an error).
  Future<void> restorePurchases() async {
    if (busy) return;
    purchasing = true;
    _notify();
    await _guard(() => sync.restore(storeAnswered: _startSettle));
    _purchaseEnded();
  }

  /// A verify-purchase outcome (a purchase, a renewal, a restore or the
  /// app-start check).
  Future<void> _onVerified(VerifyResult r) async {
    // A verified purchase or a failed one ends the wait for approval; a
    // restore that found nothing does not (the purchase still waits).
    if (purchasePending && r.message != kCloudNoSubscriptionFound) {
      purchasePending = false;
      _notify();
    }
    _purchaseEnded();
    if (r.ok) {
      if (stage != CloudStage.signedOut) {
        await refresh();
      }
      return;
    }
    // Only a user who can be waiting on a purchase hears about a failure:
    // on the subscribe step, or lapsed (restore only) with the plans shown.
    final plansShown = stage == CloudStage.subscribe ||
        (stage == CloudStage.ready && !access.canUpload);
    if (plansShown || r.message != null) {
      error = r.message ?? kCloudPurchaseUnconfirmed;
      _notify();
    }
  }

  void _takeList(BackupList l) {
    backups = l.backups;
    usedBytes = l.usedBytes ?? usedBytes;
    quotaBytes = l.quotaBytes ?? quotaBytes;
    _readOnlyUntil = l.readOnlyUntil;
    hadSubscription = l.hadSubscription;
  }

  void _forgetList() {
    backups = const [];
    _readOnlyUntil = null;
    hadSubscription = null;
  }

  // ── backup and restore ────────────────────────────────────────────────

  Future<Directory> _work() async {
    final d = await workDir();
    await d.create(recursive: true);
    return d;
  }

  /// Makes a full Open POS backup (the same zip as a backup on the device)
  /// and uploads it as it is, over HTTPS. The app does not encrypt it. The
  /// local copy is deleted when the upload ends, however it ends.
  ///
  /// THE upload: the Cloud backup screen, the sales-screen icon and
  /// automatic backup all come here. Only one runs at a time
  /// ([uploadState]); [claimed] means the caller already took the slot.
  /// [includePhotos] false leaves receipt photos out (over 250 MB).
  /// [firstUpload]: the user chose to back up this device although the
  /// account already has backups. Returns whether a backup was stored.
  Future<bool> backUpNow({
    bool claimed = false,
    String kind = 'manual',
    bool includePhotos = true,
    bool firstUpload = false,
  }) async {
    if (!claimed && !uploadState.tryBegin()) return false;
    var stored = false;
    try {
      // Never upload the sample shop, from any caller.
      if (isSampleShop()) {
        error = kCloudSampleShop;
        _notify();
        return false;
      }
      final userId = api.userId;
      if (userId == null || !access.canUpload) {
        error = userId == null ? kCloudSignInFirst : kCloudNeedsSubscription;
        await status?.failed(kCloudReasonFailed);
        _notify();
        return false;
      }
      if (needsRestoreChoice && !firstUpload) {
        error = kCloudRestoreFirstBody;
        await status?.setRestoreFirst(true);
        _notify();
        return false;
      }
      quotaFull = false;
      tooLarge = false;
      // The snapshot's START: anything changed while it is written is
      // newer than this backup.
      final started = DateTime.now();
      String? note;
      String? uploadId;
      await _guard(() async {
        final dir = await _work();
        File? zip;
        try {
          // Local steps (snapshot, checksum) read the shop's files: a
          // restore waits for them to end rather than giving up.
          uploadState.localStep = true;
          _progress('Making the backup', null);
          zip = await (includePhotos
              ? makeSnapshot(dir, deviceName)
              : (makeSnapshotNoPhotos ?? makeSnapshot)(dir, deviceName));
          _stopIfAsked();
          if (await zip.length() > maxBackupBytes) {
            if (!includePhotos || kind != 'auto') {
              tooLarge = includePhotos;
              throw UploadException(includePhotos
                  ? kCloudTooLarge
                  : 'This backup is over 250 MB even without receipt photos.');
            }
            // Automatic: the same backup without the photos, and a note.
            await zip.delete();
            zip = null;
            zip = await (makeSnapshotNoPhotos ?? makeSnapshot)(dir, deviceName);
            if (await zip.length() > maxBackupBytes) {
              throw UploadException(
                  'This backup is over 250 MB even without receipt photos.');
            }
            note = kCloudNoPhotosNote;
          }
          _stopIfAsked();
          // The file's SHA-256 goes to the server with the upload and comes
          // back in the list, so a restore can tell a damaged download. It
          // is a corruption check only.
          final sum = await sha256OfFile(zip);
          final size = await zip.length();
          uploadState.localStep = false;
          _stopIfAsked();
          // The backup's id is chosen here: the server must answer for
          // this id and no other.
          final backupId = const Uuid().v4();
          final Map<String, dynamic> t;
          try {
            t = await api.invoke('begin-upload', {
              'size_bytes': size,
              'kind': kind,
              'backup_id': backupId,
              'schema_version': schemaVersion,
              'sha256': sum,
              'device_id': deviceId,
              'device_name': deviceName,
            });
          } on CloudApiException catch (e) {
            if (e.code == 'over_quota') {
              quotaFull = true;
              int? n(Object? v) => v is num ? v.toInt() : null;
              usedBytes = n(e.details?['used_bytes']) ?? usedBytes;
              quotaBytes = n(e.details?['quota_bytes']) ?? quotaBytes;
            }
            rethrow;
          }
          final ticket = UploadTicket(
              (t['upload_id'] ?? t['backup_id']) as String,
              t['object_path'] as String);
          uploadId = ticket.uploadId;
          // The session must be for the backup id this device chose, in
          // this account's own folder; otherwise close it (finally, below)
          // and upload nothing.
          if (ticket.uploadId.toLowerCase() != backupId ||
              !ticket.objectPath.startsWith('$userId/')) {
            throw UploadException(kCloudUploadMismatch);
          }
          _progress('Uploading', 0);
          await TusUploader(
            client: api.httpClient,
            accessToken: api.accessToken,
            anonKey: api.config.anonKey,
            endpoint: api.config.tusEndpoint,
            cancelled: () => uploadState.cancelRequested,
          ).upload(zip, ticket.objectPath,
              onProgress: (s, total) =>
                  _progress('Uploading', total == 0 ? 1 : s / total));
          _stopIfAsked();
          await api.invoke('finish-upload', {'backup_id': ticket.uploadId});
          uploadId = null;
          stored = true;
          _history = true;
          await status?.backedUp(started, note: note);
          _takeList(await api.listBackups());
        } finally {
          uploadState.localStep = false;
          if (zip != null && await zip.exists()) await zip.delete();
          // Failed or stopped after the server opened a session: close it.
          final id = uploadId;
          if (id != null) await api.abortUpload(id);
        }
      });
      if (!stored) {
        await status?.failed(
            error == kCloudOffline ? kCloudReasonOffline : kCloudReasonFailed);
      }
      return stored;
    } finally {
      uploadState.end();
    }
  }

  void _stopIfAsked() {
    if (uploadState.cancelRequested) throw UploadCancelledException();
  }

  /// Removes one cloud backup for good (after the user confirmed).
  /// A server error (any 5xx) is safe to retry: "Try again".
  Future<void> deleteBackup(RemoteBackup b) => _guard(() async {
        try {
          await api.deleteBackup(b.id);
        } on CloudApiException catch (e) {
          if (e.status >= 500) {
            throw CloudApiException(e.status, e.code, kCloudDeleteFailed);
          }
          rethrow;
        }
        quotaFull = false;
        _takeList(await api.listBackups());
      });

  /// Downloads [b], an Open POS backup zip, for the app's own restore.
  /// Delete the zip with [discard] afterwards. Null when refused or failed
  /// ([error] says why).
  ///
  /// Checked, in this order, and the file deleted when any fails:
  /// 1. Before a byte is downloaded: the listed schemaVersion is not newer
  ///    than this app's; the list gives a SHA-256 ([kCloudOldBackup] if
  ///    not: only test builds of the earlier design uploaded without one,
  ///    and a file with nothing to check it against is never restored);
  ///    and the listed size is one a backup can have.
  /// 2. The file is exactly the listed size (the download stops at the
  ///    first byte past it) and its SHA-256 is the listed one
  ///    ([kCloudDamaged] if not): the file was not damaged on the way or
  ///    at rest. Nothing more is claimed for it.
  /// 3. It is an Open POS backup, and its own manifest's schemaVersion is
  ///    not newer than this app's (the app's restore checks that again).
  /// The manifest's date is compared with the listed one
  /// ([CloudRestore.dateMismatch]); the final confirmation shows the
  /// manifest's date and device.
  Future<CloudRestore?> download(RemoteBackup b) async {
    if (api.userId == null || !access.canRestore) return null;
    // Refused before a byte is downloaded when the listing says it is
    // from a newer app.
    final sv = b.schemaVersion;
    if (sv != null && sv > schemaVersion) {
      error = kCloudNewerBackup;
      _notify();
      return null;
    }
    // No SHA-256 in the list: nothing to check the file against, so it is
    // not downloaded at all.
    final want = b.sha256;
    if (want == null) {
      error = kCloudOldBackup;
      _notify();
      return null;
    }
    // The limit is the service's own (not this device's upload setting).
    if (b.sizeBytes <= 0 || b.sizeBytes > kCloudMaxBackupBytes) {
      error = kCloudDamaged;
      _notify();
      return null;
    }
    CloudRestore? out;
    await _guard(() async {
      final dir = await _work();
      final zip = File(p.join(dir.path, 'cloud-restore-${b.id}.zip'));
      var keep = false;
      try {
        _progress('Downloading', null);
        final url = await api.downloadUrl(b.id);
        try {
          await api.download(url, zip,
              expectedBytes: b.sizeBytes,
              onProgress: (r, t) =>
                  _progress('Downloading', t == null || t == 0 ? null : r / t));
        } on CloudApiException catch (e) {
          if (e.code != kDownloadSizeMismatch) rethrow;
          error = kCloudDamaged;
          return;
        }
        _progress('Checking', null);
        if (await sha256OfFile(zip) != want) {
          error = kCloudDamaged;
          return;
        }
        final CloudZipInfo info;
        try {
          info = await inspectZip(zip);
        } catch (e) {
          debugPrint('Cloud backup: not a backup zip (${e.runtimeType})');
          error = kCloudDamaged;
          return;
        }
        // The file's own schemaVersion is the one that counts.
        if (info.schemaVersion > schemaVersion) {
          error = kCloudNewerBackup;
          return;
        }
        final made = info.madeAt;
        final dateMismatch =
            made.isBefore(b.createdAt.subtract(kCloudDateSlackBefore)) ||
                made.isAfter(b.createdAt.add(kCloudDateSlackAfter));
        out = CloudRestore(zip, made, info.deviceName, dateMismatch);
        keep = true;
      } finally {
        if (!keep) await discard(zip);
      }
    });
    return out;
  }

  Future<void> discard(File f) async {
    try {
      if (await f.exists()) await f.delete();
    } on FileSystemException {/* swept with the share folder */}
  }

  void _progress(String what, double? f) {
    progress = what;
    fraction = f;
    if (uploadState.running) uploadState.progress(what, f);
    _notify();
  }

  /// Runs [task], turning failures into [error] and clearing progress.
  Future<void> _guard(Future<void> Function() task) async {
    error = null;
    try {
      await task();
    } on CloudApiException catch (e) {
      error = e.message;
    } on UploadException catch (e) {
      error = e.message;
    } on AppleSignInFailed catch (e) {
      error = kCloudAppleFailed;
      debugPrint('Cloud backup: Apple sign-in ${e.code}');
    } on SocketException {
      error = kCloudOffline;
    } catch (e) {
      error = kCloudOffline;
      // The type only: an error's text can carry a URL or a token.
      debugPrint('Cloud backup: ${e.runtimeType}');
    } finally {
      progress = null;
      fraction = null;
      _notify();
    }
  }

  // ── account ───────────────────────────────────────────────────────────

  Future<void> signOut() async {
    await api.signOut();
    await _eraseLocal();
    _set(CloudStage.signedOut);
  }

  /// Delete account (after the user confirmed). The store subscription is
  /// not cancelled by this (the UI says how to cancel it).
  ///
  /// 1. Sign in with Apple again, for a one-time Apple code the server uses
  ///    to revoke this app's Apple tokens (App Review 5.1.1(v)). Closed (or
  ///    Apple's `unknown`): nothing is sent, [kCloudNotDeleted]. The sheet
  ///    failed: nothing is sent, [kCloudAppleFailed].
  /// 2. On the device, before any request: the new identity token's Apple
  ///    ID (`sub`) must be the one this account signed in with
  ///    ([CloudSession.appleSub]). Not known for this session:
  ///    [kCloudDeleteSignInAgain]. Another Apple ID: [kCloudOtherAppleId].
  ///    Either way nothing is sent and nothing here changes.
  /// 3. Always a fresh sign-in with that token (the server wants one from
  ///    the last 10 minutes), which must be this same account; else the
  ///    session is put back, nothing is deleted ([kCloudDeleteNotConfirmed]).
  /// 4. delete-account with the code; then this device's cloud sign-in is
  ///    erased.
  Future<void> deleteAccount() async {
    final session = api.session;
    if (session == null || busy) return;
    await _signingIn(() async {
      final AppleCredential cred;
      try {
        cred = await apple.signIn();
      } on AppleSignInCancelled {
        error = kCloudNotDeleted;
        return;
      } on AppleSignInFailed catch (e) {
        if (e.code != 'unknown') rethrow;
        // Some iOS versions report a dismissed sheet as `unknown`.
        error = kCloudNotDeleted;
        return;
      }
      final known = session.appleSub;
      if (known == null) {
        error = kCloudDeleteSignInAgain;
        return;
      }
      if (appleSubOfIdToken(cred.identityToken) != known) {
        error = kCloudOtherAppleId;
        return;
      }
      final fresh = await api.signInWithApple(
          idToken: cred.identityToken, rawNonce: cred.rawNonce);
      if (fresh.userId != session.userId) {
        await api.restoreSession(session);
        error = kCloudDeleteNotConfirmed;
        return;
      }
      try {
        await api.invoke('delete-account',
            {'apple_authorization_code': cred.authorizationCode});
      } on CloudApiException catch (e) {
        if (e.code == 'reauth_required') {
          throw CloudApiException(e.status, e.code, kCloudDeleteNeedsSignIn);
        }
        rethrow;
      }
      api.forget();
      await _eraseLocal();
      accountDeleted = true;
      _set(CloudStage.signedOut);
    });
  }

  Future<void> _eraseLocal() async {
    await status?.clear();
    access = CloudAccess.none;
    purchasePending = false;
    _forgetList();
    _history = false;
    await eraseCloudLocalState(store: store, workDir: workDir);
  }

  @override
  void dispose() {
    _disposed = true;
    _settle?.cancel();
    _syncSub.cancel();
    _notBoughtSub.cancel();
    super.dispose();
  }
}
