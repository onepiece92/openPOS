import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import 'package:pos_app/features/cloud_backup/crypto/backup_crypto.dart';
import 'package:pos_app/features/cloud_backup/crypto/envelope.dart';
import 'package:pos_app/features/cloud_backup/crypto/errors.dart';
import 'package:pos_app/features/cloud_backup/crypto/kdf.dart';
import 'package:pos_app/features/cloud_backup/crypto/passphrase_strength.dart';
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

  /// Subscribed, but no key yet: choose a passphrase.
  setPassphrase,

  /// A key exists on the server; this device needs the passphrase or the
  /// recovery words to unlock it.
  locked,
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
    'Use the Apple ID you signed in with to delete this account.';

/// "Back up now" while the sample shop is loaded: practice data is never
/// uploaded.
const kCloudSampleShop =
    'This is a sample shop. Cloud backup starts when you start your real shop.';
const kCloudLockedBody =
    'Enter your passphrase to use your cloud backups on this device.';
const kCloudAlreadySetUp = 'Cloud backup was already set up on another '
    'device; enter that passphrase or your recovery words.';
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
/// chose (and sealed in the file). The upload is abandoned.
const kCloudUploadMismatch =
    "Cloud backup answered for a different backup. Nothing was uploaded. "
    'Try again.';

/// This device backed up later than the newest backup the server lists:
/// the only sign of a server hiding the newest backups.
const kCloudMissingBackups =
    'Newer backups from this device are missing from the list.';

/// A downloaded and decrypted cloud backup, ready for the app's restore.
class CloudRestore {
  const CloudRestore(this.zip, this.meta, this.dateMismatch);

  /// The plain Open POS backup zip. Delete it with
  /// [CloudController.discard].
  final File zip;

  /// What the file itself says (sealed): authoritative over the listing.
  final BackupMeta meta;

  /// The sealed date is not the listed one (outside listed − 2 h to
  /// listed + 10 min): the final confirmation warns and defaults to Cancel.
  final bool dateMismatch;
}

/// How far the sealed date may fall before the listed one (a long upload,
/// the device clock) and after it (clock skew) and still match. Narrow on
/// purpose: an older backup re-listed with a fresh date must not fit.
const kCloudDateSlackBefore = Duration(hours: 2);
const kCloudDateSlackAfter = Duration(minutes: 10);

/// The largest encrypted backup the server takes (250 MiB).
const kCloudMaxBackupBytes = 262144000;

/// The encrypted size of a [plain]-byte zip, rounded up: the header, the
/// wrapped key and metadata, and one 16-byte tag per 64 KiB chunk.
int estimateCipherBytes(int plain) => plain + (plain ~/ 65536 + 1) * 16 + 4096;

/// Settings-box key: this install has written Cloud backup items to the
/// Keychain. Keychain items outlive an uninstall on iOS, so a fresh
/// install (no key) erases any it finds before reading them.
const kCloudKeychainOwnedKey = 'cloud_backup_keychain_owned';

/// The working folder for encrypted uploads and decrypted restores:
/// `<temp>/openpos_share/cloud_backup`, inside the share folder that the
/// launch sweep and a factory reset already clear, and erased again by
/// [eraseCloudLocalState].
const kCloudWorkFolder = 'cloud_backup';

/// Erases everything Cloud backup keeps on this device: the session, the
/// cached master key, and pending uploads or decrypted files. Never touches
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
    this.device,
    required this.keychainOwned,
    required this.markKeychainOwned,
    this.status,
    CloudUploadState? uploadState,
    required this.schemaVersion,
    KeyManager? keys,
    this.crypto = const BackupCrypto(),
    this.deviceLabel = 'iPhone or iPad',
    this.maxBackupBytes = kCloudMaxBackupBytes,
    bool Function()? isSampleShop,
    this.apple = const PluginAppleSignIn(),
  })  : isSampleShop = isSampleShop ?? _never,
        keys = keys ?? const KeyManager(kdf: IsolateKdf()),
        uploadState = uploadState ?? CloudUploadState() {
    _syncSub = sync.results.listen(_onVerified);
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
  /// existing snapshot code).
  final Future<File> Function(Directory dir) makeSnapshot;

  /// The same without receipt photos (null: [makeSnapshot]).
  final Future<File> Function(Directory dir)? makeSnapshotNoPhotos;

  /// This install's id and name (null in tests: [deviceLabel]).
  final CloudDevice? device;
  final bool Function() keychainOwned;
  final Future<void> Function() markKeychainOwned;

  /// The local status cache the nav item and the sales-screen icon read.
  final CloudStatusCache? status;

  /// The one upload slot, shared with every other way to start a backup.
  final CloudUploadState uploadState;

  /// This app's database schemaVersion: sealed in every backup it makes;
  /// a backup with a higher one is never restored.
  final int schemaVersion;
  final KeyManager keys;
  final BackupCrypto crypto;
  final String deviceLabel;

  /// The largest encrypted backup the server takes.
  final int maxBackupBytes;

  /// The sample shop is loaded: [backUpNow] refuses ([kCloudSampleShop]).
  final bool Function() isSampleShop;
  static bool _never() => false;

  CloudStage stage = CloudStage.starting;
  CloudAccess access = CloudAccess.none;
  KeyEnvelope? envelope;
  Uint8List? _mk;

  /// [keyCheckOf] the cached key.
  String? _mkCheck;
  List<RemoteBackup> backups = const [];

  /// The account's space, from the last listing.
  int? usedBytes;
  int? quotaBytes;

  /// The last upload was refused: the cloud space is full.
  bool quotaFull = false;

  /// The last manual backup was over 250 MB with receipt photos.
  bool tooLarge = false;

  /// A backup made or restored here this session (when there is no
  /// [status] to remember it).
  bool _history = false;
  List<Plan>? plans;
  String? error;

  /// What a long task is doing ("Encrypting", "Uploading"…) and how far.
  String? progress;
  double? fraction;
  bool get busy => progress != null || signingIn;

  /// Sign in with Apple is under way (the sheet, then the server).
  bool signingIn = false;

  /// Set after the account was deleted, for the one-time note.
  bool accountDeleted = false;

  late final StreamSubscription<VerifyResult> _syncSub;
  bool _disposed = false;

  String? get email => api.email;
  bool get isUnlocked => _mk != null;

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
      final s = await api.loadSession();
      if (s == null) {
        // No sign-in: no key may stay behind.
        await store.delete(CloudSecrets.masterKey);
        return _set(CloudStage.signedOut);
      }
      await _loadCachedKey(s.userId);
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
      final s = await api.signInWithApple(
          idToken: cred.identityToken, rawNonce: cred.rawNonce);
      // A key cached for another account is dropped here.
      await _loadCachedKey(s.userId);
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

  /// Decides which step the signed-in user is on.
  Future<void> refresh() async {
    _set(CloudStage.loading);
    try {
      access = await api.myAccess();
      await status?.setAccess(access.name);
      envelope = await api.fetchEnvelope();
      // The cached key must be this envelope's key.
      if (_mk != null && !await _keyMatches(envelope)) await _dropKey();
      if (envelope == null) {
        if (!access.canUpload) return _set(CloudStage.subscribe);
        return _set(CloudStage.setPassphrase);
      }
      if (!access.canRestore) return _set(CloudStage.subscribe);
      if (_mk == null) return _set(CloudStage.locked);
      _takeList(await api.listBackups());
      _set(CloudStage.ready);
    } on CloudApiException catch (e) {
      if (api.session == null) {
        await _dropKey();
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
    if (uid == null) return;
    await _guard(() => sync.billing.buy(plan, userId: uid));
  }

  Future<void> restorePurchases() => _guard(sync.restore);

  /// A verify-purchase outcome (a purchase, a renewal, a restore or the
  /// app-start check).
  Future<void> _onVerified(VerifyResult r) async {
    if (r.ok) {
      if (stage != CloudStage.signedOut) {
        await refresh();
      }
      return;
    }
    // Only a user waiting on the subscribe step hears about a failure.
    if (stage == CloudStage.subscribe || r.message != null) {
      error = r.message ?? kCloudPurchaseUnconfirmed;
      _notify();
    }
  }

  // ── keys ──────────────────────────────────────────────────────────────

  static String? passphraseProblem(String p) => checkPassphrase(p).problem;

  /// Makes the keys on this device. Nothing leaves it until [commitKeys].
  Future<NewKeys> createKeys(String passphrase) => keys.createKeys(passphrase);

  /// Saves the wrapped key (never the passphrase or the words) and unlocks.
  ///
  /// The server takes one envelope per account, ever: when another device
  /// got there first, its envelope is fetched and this device has to
  /// unlock it (stage [CloudStage.locked], [kCloudAlreadySetUp]).
  Future<void> commitKeys(NewKeys k) async {
    var raced = false;
    await _guard(() async {
      try {
        await api.saveEnvelope(k.envelope);
      } on EnvelopeExistsException {
        raced = true;
        envelope = await api.fetchEnvelope();
        await _dropKey();
        return;
      }
      envelope = k.envelope;
      await _cacheKey(k.masterKey);
      await refresh();
    });
    if (raced) _set(CloudStage.locked, err: kCloudAlreadySetUp);
  }

  Future<void> unlockWithPassphrase(String passphrase) async {
    final mk = await keys.unlockWithPassphrase(envelope!, passphrase);
    await _cacheKey(mk);
    await refresh();
  }

  Future<void> unlockWithRecovery(List<String> words) async {
    final mk = await keys.unlockWithRecovery(envelope!, words);
    await _cacheKey(mk);
    await refresh();
  }

  /// The key is cached with the account it belongs to and its check
  /// value: {user_id, mk, key_check}.
  Future<void> _cacheKey(Uint8List mk) async {
    final uid = api.userId;
    if (uid == null) return;
    _mk = mk;
    _mkCheck = await keyCheckOf(mk);
    await store.write(
        CloudSecrets.masterKey,
        jsonEncode(
            {'user_id': uid, 'mk': base64.encode(mk), 'key_check': _mkCheck}));
  }

  /// Reads the cached key; drops it unless it is [userId]'s.
  Future<void> _loadCachedKey(String userId) async {
    _mk = null;
    _mkCheck = null;
    final raw = await store.read(CloudSecrets.masterKey);
    if (raw == null) return;
    try {
      final j = jsonDecode(raw) as Map<String, dynamic>;
      final mk = base64.decode(j['mk'] as String);
      final kcv = j['key_check'] as String?;
      if (j['user_id'] == userId &&
          mk.length == 32 &&
          kcv != null &&
          kcv == await keyCheckOf(mk)) {
        _mk = mk;
        _mkCheck = kcv;
        return;
      }
    } catch (_) {/* an old or damaged entry: dropped below */}
    await store.delete(CloudSecrets.masterKey);
  }

  Future<bool> _keyMatches(KeyEnvelope? env) async {
    if (env == null) return false;
    final want = env.keyCheck;
    // An envelope from before key checks ('' counts as none).
    if (want == null || want.isEmpty) return true;
    return want == (_mkCheck ??= await keyCheckOf(_mk!));
  }

  Future<void> _dropKey() async {
    _mk = null;
    _mkCheck = null;
    try {
      await store.delete(CloudSecrets.masterKey);
    } catch (_) {}
  }

  void _takeList(BackupList l) {
    backups = l.backups;
    usedBytes = l.usedBytes ?? usedBytes;
    quotaBytes = l.quotaBytes ?? quotaBytes;
  }

  // ── backup and restore ────────────────────────────────────────────────

  Future<Directory> _work() async {
    final d = await workDir();
    await d.create(recursive: true);
    return d;
  }

  /// Makes a full Open POS backup, encrypts it on this device and uploads
  /// the ciphertext. Plain files are deleted as soon as they are encrypted.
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
      final mk = _mk;
      final userId = api.userId;
      if (mk == null || userId == null || !access.canUpload) {
        error = access.canUpload ? kCloudLockedBody : kCloudNeedsSubscription;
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
        final out = File(
            p.join(dir.path, '${DateTime.now().microsecondsSinceEpoch}.opcb'));
        try {
          // Local steps (snapshot, encrypt) read the shop's files: a
          // restore waits for them to end rather than giving up.
          uploadState.localStep = true;
          _progress('Making the backup', null);
          zip = await (includePhotos
              ? makeSnapshot(dir)
              : (makeSnapshotNoPhotos ?? makeSnapshot)(dir));
          _stopIfAsked();
          if (estimateCipherBytes(await zip.length()) > maxBackupBytes) {
            if (!includePhotos || kind != 'auto') {
              tooLarge = includePhotos;
              throw UploadException(includePhotos
                  ? kCloudTooLarge
                  : 'This backup is over 250 MB even without receipt photos.');
            }
            // Automatic: the same backup without the photos, and a note.
            await zip.delete();
            zip = null;
            zip = await (makeSnapshotNoPhotos ?? makeSnapshot)(dir);
            if (estimateCipherBytes(await zip.length()) > maxBackupBytes) {
              throw UploadException(
                  'This backup is over 250 MB even without receipt photos.');
            }
            note = kCloudNoPhotosNote;
          }
          _progress('Encrypting', null);
          // The backup's id is chosen here and sealed in the file, so a
          // restore can tell this backup from any other.
          final backupId = const Uuid().v4();
          await crypto.encryptFile(
              src: zip,
              dest: out,
              masterKey: mk,
              userId: userId,
              backupId: backupId,
              kind: kind,
              schemaVersion: schemaVersion,
              deviceId: deviceId,
              deviceName: deviceName,
              cancelled: () => uploadState.cancelRequested);
          await zip.delete();
          zip = null;
          uploadState.localStep = false;
          _stopIfAsked();
          final Map<String, dynamic> t;
          try {
            t = await api.invoke('begin-upload', {
              'size_bytes': await out.length(),
              'kind': kind,
              'backup_id': backupId,
              'schema_version': schemaVersion,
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
          // The session must be the backup sealed in the file; otherwise
          // close it (finally, below) and upload nothing.
          if (ticket.uploadId.toLowerCase() != backupId) {
            throw UploadException(kCloudUploadMismatch);
          }
          _progress('Uploading', 0);
          await TusUploader(
            client: api.httpClient,
            accessToken: api.accessToken,
            anonKey: api.config.anonKey,
            endpoint: api.config.tusEndpoint,
            cancelled: () => uploadState.cancelRequested,
          ).upload(out, ticket.objectPath,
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
          if (zip != null && await zip.exists()) await zip.delete();
          if (await out.exists()) await out.delete();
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

  /// Downloads and decrypts [b] into a plain Open POS backup zip, for the
  /// app's own restore. Delete the zip with [discard] afterwards. Null when
  /// refused or failed ([error] says why).
  ///
  /// The listing is the server's word; the file's sealed header and meta
  /// are the user's own. The file must be backup [b] of this account
  /// (checked before decrypting), its sealed schemaVersion must not be
  /// newer than this app's, and its sealed date is compared with the
  /// listed one ([CloudRestore.dateMismatch]). Whatever the listing says,
  /// the final confirmation shows the sealed date and device.
  Future<CloudRestore?> download(RemoteBackup b) async {
    final mk = _mk;
    final userId = api.userId;
    if (mk == null || userId == null || !access.canRestore) return null;
    // Refused before a byte is downloaded when the listing says it is
    // from a newer app.
    final sv = b.schemaVersion;
    if (sv != null && sv > schemaVersion) {
      error = kCloudNewerBackup;
      _notify();
      return null;
    }
    CloudRestore? out;
    await _guard(() async {
      final dir = await _work();
      final enc = File(p.join(dir.path, '${b.id}.opcb'));
      final plain = File(p.join(dir.path, 'cloud-restore-${b.id}.zip'));
      try {
        _progress('Downloading', null);
        final url = await api.downloadUrl(b.id);
        await api.download(url, enc,
            onProgress: (r, t) =>
                _progress('Downloading', t == null || t == 0 ? null : r / t));
        _progress('Decrypting', null);
        final meta = await crypto.decryptFile(
            src: enc,
            dest: plain,
            masterKey: mk,
            expectedUserId: userId,
            expectedBackupId: b.id);
        // The sealed schemaVersion is the one that counts.
        if (meta.schemaVersion > schemaVersion) {
          await discard(plain);
          error = kCloudNewerBackup;
          return;
        }
        final sealed = meta.createdAt;
        final dateMismatch =
            sealed.isBefore(b.createdAt.subtract(kCloudDateSlackBefore)) ||
                sealed.isAfter(b.createdAt.add(kCloudDateSlackAfter));
        out = CloudRestore(plain, meta, dateMismatch);
      } finally {
        if (await enc.exists()) await enc.delete();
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
    } on CryptoException catch (e) {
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
  /// 4. delete-account with the code; then this device's cloud sign-in and
  ///    key are erased.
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
    _mk = null;
    envelope = null;
    access = CloudAccess.none;
    backups = const [];
    _mkCheck = null;
    _history = false;
    await eraseCloudLocalState(store: store, workDir: workDir);
  }

  @override
  void dispose() {
    _disposed = true;
    _syncSub.cancel();
    super.dispose();
  }
}
