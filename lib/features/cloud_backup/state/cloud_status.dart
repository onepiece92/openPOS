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
const kCloudStatusKeys = [
  kCloudAccessCacheKey,
  kCloudLastBackupAtKey,
  kCloudLastErrorKey,
  ...kCloudAutoKeys,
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

  Future<void> setAccess(String a) async {
    if (access != a) await box.put(kCloudAccessCacheKey, a);
  }

  /// Any successful upload (a tap or automatic): also ends automatic
  /// backup's failure back-off and its closed-day flag.
  Future<void> backedUp(DateTime at) async {
    await box.put(kCloudLastBackupAtKey, at.toUtc().toIso8601String());
    for (final k in [kCloudLastErrorKey, ...kCloudAutoKeys]) {
      if (box.containsKey(k)) await box.delete(k);
    }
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
  String? phase;
  double? fraction;

  bool get running => _running;

  /// Claims the one upload slot, synchronously. False when one is running.
  bool tryBegin() {
    if (_running) return false;
    _running = true;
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
    phase = null;
    fraction = null;
    notifyListeners();
  }
}
