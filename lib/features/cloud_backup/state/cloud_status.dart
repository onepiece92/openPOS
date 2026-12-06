import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';

/// Settings-box keys: what the nav item and the sales-screen icon show,
/// written by the controller so those can be drawn from local state only
/// (no Keychain, no network). None of it is secret.
const kCloudAccessCacheKey = 'cloud_backup_access'; // upload | read | none
const kCloudLastBackupAtKey = 'cloud_backup_last_at';
const kCloudLastErrorKey = 'cloud_backup_last_error';

/// Automatic backup's failure back-off and close-day flag (see
/// auto_backup.dart).
const kCloudAutoFailuresKey = 'cloud_backup_auto_failures';
const kCloudAutoRetryAtKey = 'cloud_backup_auto_retry_at';

/// A day was closed and its backup has not gone up yet.
const kCloudAutoPendingKey = 'cloud_backup_auto_pending';
const kCloudAutoKeys = [
  kCloudAutoFailuresKey,
  kCloudAutoRetryAtKey,
  kCloudAutoPendingKey,
];

/// When the device last sent its subscription to verify-purchase on its
/// own (app start).
const kCloudLastVerifyKey = 'cloud_backup_last_verify_at';

/// A note on the last backup ("without receipt photos").
const kCloudLastNoteKey = 'cloud_backup_last_note';

/// This device has made or restored a cloud backup for this account.
/// Until then, automatic backup never uploads over an account that
/// already has backups (an empty new phone would bury the real shop).
const kCloudDeviceHistoryKey = 'cloud_backup_device_history';

/// The account has backups and this device none: automatic backup waits
/// for the user to restore or to choose to back up anyway.
const kCloudRestoreFirstKey = 'cloud_backup_restore_first';

/// When a shop setting last changed (for the icon's "changes not backed
/// up yet"; settings have no timestamps of their own).
const kCloudSettingsChangedAtKey = 'cloud_backup_settings_changed_at';

const kCloudStatusKeys = [
  kCloudAccessCacheKey,
  kCloudLastBackupAtKey,
  kCloudLastErrorKey,
  kCloudLastVerifyKey,
  kCloudLastNoteKey,
  kCloudDeviceHistoryKey,
  kCloudRestoreFirstKey,
  kCloudSettingsChangedAtKey,
  ...kCloudAutoKeys,
];

/// This install's identity for Cloud backup (not secret, kept across a
/// restore, gone with a factory reset).
const kCloudDeviceIdKey = 'cloud_backup_device_id';
const kCloudDeviceNameKey = 'cloud_backup_device_name';

/// Everything Cloud backup keeps in the settings box for THIS device; a
/// restore puts these back as they were (see cloudBackupKeysAfterRestore).
const kCloudDeviceKeys = [
  ...kCloudStatusKeys,
  kCloudDeviceIdKey,
  kCloudDeviceNameKey
];

/// Short reasons the icon shows.
const kCloudReasonOffline = 'No internet';
const kCloudReasonFailed = 'Backup failed';

/// The cached Cloud backup status in the settings box.
class CloudStatusCache {
  const CloudStatusCache(this.box);
  final Box<dynamic> box;

  /// The last `my_access()` answer; null when nobody is signed in.
  String? get access => box.get(kCloudAccessCacheKey) as String?;
  DateTime? get lastBackupAt =>
      DateTime.tryParse('${box.get(kCloudLastBackupAtKey)}')?.toLocal();
  String? get lastError => box.get(kCloudLastErrorKey) as String?;

  /// Signed in with an active, verified subscription.
  bool get subscribed => access == 'upload';
  String? get lastNote => box.get(kCloudLastNoteKey) as String?;
  bool get deviceHasHistory => box.get(kCloudDeviceHistoryKey) == true;
  bool get restoreFirst => box.get(kCloudRestoreFirstKey) == true;

  /// Made or restored a cloud backup: automatic backup may run.
  Future<void> markDeviceHistory() async {
    if (!deviceHasHistory) await box.put(kCloudDeviceHistoryKey, true);
    if (restoreFirst) await box.delete(kCloudRestoreFirstKey);
  }

  Future<void> setRestoreFirst(bool v) async {
    if (v == restoreFirst) return;
    v
        ? await box.put(kCloudRestoreFirstKey, true)
        : await box.delete(kCloudRestoreFirstKey);
  }

  Future<void> setAccess(String a) async {
    if (access != a) await box.put(kCloudAccessCacheKey, a);
  }

  /// Any successful upload (a tap or automatic): also ends automatic
  /// backup's failure back-off and its closed-day flag.
  /// [at] is when the snapshot was STARTED: a change made while it was
  /// being written counts as not backed up. [note]: shown with it.
  Future<void> backedUp(DateTime at, {String? note}) async {
    await box.put(kCloudLastBackupAtKey, at.toUtc().toIso8601String());
    for (final k in [
      kCloudLastErrorKey,
      kCloudRestoreFirstKey,
      ...kCloudAutoKeys,
      if (note == null) kCloudLastNoteKey,
    ]) {
      if (box.containsKey(k)) await box.delete(k);
    }
    if (note != null) await box.put(kCloudLastNoteKey, note);
    if (!deviceHasHistory) await box.put(kCloudDeviceHistoryKey, true);
  }

  Future<void> failed(String reason) => box.put(kCloudLastErrorKey, reason);

  /// Sign-out, delete account, reset, Start fresh.
  Future<void> clear() => box.deleteAll(kCloudStatusKeys);

  ValueListenable<Box<dynamic>> listenable() =>
      box.listenable(keys: kCloudStatusKeys);
}

/// An upload in progress, shared by every place that can start one (the
/// Cloud backup screen, the sales-screen icon, automatic backup),
/// so only one runs at a time. In memory only.
class CloudUploadState extends ChangeNotifier {
  bool _running = false;
  bool _cancel = false;
  String? phase;
  double? fraction;

  bool get running => _running;

  /// Someone asked the running upload to stop (the switch went off, a
  /// restore from a file is starting). The upload checks this between
  /// steps and chunks and aborts its server session.
  bool get cancelRequested => _cancel;

  void requestCancel() {
    if (_running) _cancel = true;
  }

  /// The upload is in a local step (snapshot or checksum) that reads the
  /// shop's files.
  bool get localStep => _local;
  set localStep(bool v) {
    if (_local == v) return;
    _local = v;
    notifyListeners();
  }

  bool _local = false;

  /// Asks a running upload to stop and waits for it to end. While it is in
  /// a local step (snapshot, checksum) this always waits for that step to
  /// end, however long: a restore must never swap files under it. Once
  /// only the network is left, it gives up after [timeout].
  Future<void> cancelAndWait(
      {Duration timeout = const Duration(seconds: 30)}) async {
    if (!_running) return;
    requestCancel();
    final done = Completer<void>();
    var timedOut = false;
    void check() {
      if (done.isCompleted) return;
      if (!_running || (timedOut && !_local)) done.complete();
    }

    final timer = Timer(timeout, () {
      timedOut = true;
      check();
    });
    addListener(check);
    try {
      await done.future;
    } finally {
      timer.cancel();
      removeListener(check);
    }
  }

  /// Claims the one upload slot, synchronously. False when one is running.
  bool tryBegin() {
    if (_running) return false;
    _running = true;
    _cancel = false;
    phase = null;
    fraction = null;
    notifyListeners();
    return true;
  }

  void progress(String p, double? f) {
    phase = p;
    fraction = f;
    notifyListeners();
  }

  void end() {
    _running = false;
    _cancel = false;
    _local = false;
    phase = null;
    fraction = null;
    notifyListeners();
  }
}
