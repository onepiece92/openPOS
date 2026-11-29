import 'package:hive_flutter/hive_flutter.dart';

import 'package:pos_app/features/cloud_backup/data/background_tasks.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_status.dart';

/// Automatic Cloud backup, "about daily".
///
/// Triggers: the app opens or comes back to the front and the last cloud
/// backup is 24 hours old (or there is none); a day was closed; iOS wakes
/// the app for its background task. Each one goes through [AutoCloudBackup.trigger],
/// which checks, in this order and before anything leaves the device:
/// Cloud backup is on, the cached `my_access()` says "upload" (signed in,
/// verified subscription), a backup is due, no failure back-off is
/// waiting, no upload is running, and the key is unlocked on this device.
/// Only then does it run THE upload (the same one, and the same single
/// slot, as "Back up now"); the controller then confirms the subscription
/// with the server before it uploads anything.

/// A backup is due once the last one is this old.
const kAutoBackupEvery = Duration(hours: 24);

/// Waits after the 1st, 2nd, 3rd… failure in a row; the last one repeats.
/// Reset by a successful backup.
const kAutoBackupBackoff = [
  Duration(minutes: 15),
  Duration(hours: 1),
  Duration(hours: 4),
  Duration(hours: 12),
  Duration(hours: 24),
];

Duration autoBackupBackoff(int failures) => kAutoBackupBackoff[
    (failures < 1 ? 1 : failures).clamp(1, kAutoBackupBackoff.length) - 1];

/// How long after the app opens the open check runs, so startup (and the
/// on-device automatic backup) go first.
const kAutoBackupOpenDelay = Duration(seconds: 20);

/// Shown on the Cloud backup screen.
const kCloudAutoLine = 'Automatic backup: about daily';

enum AutoBackupTrigger { appOpen, resume, closeDay, background }

enum AutoBackupResult {
  /// Off, signed out, no subscription, or the key is not on this device.
  ineligible,
  notDue,

  /// A failure back-off is still running.
  waiting,

  /// An upload is already running (a tap, or another trigger).
  busy,
  backedUp,
  failed,
  offline,
}

/// The outcome of one run of THE upload.
enum CloudRunOutcome {
  /// The slot was taken: nothing ran.
  ignored,
  backedUp,
  failed,
  offline,

  /// The server said this account cannot upload right now, or the key is
  /// locked: nothing was uploaded.
  notReady,
}

/// The back-off and the close-day flag, in the settings box.
class AutoBackupSchedule {
  const AutoBackupSchedule(this.box);
  final Box<dynamic> box;

  int get failures => (box.get(kCloudAutoFailuresKey) as int?) ?? 0;
  DateTime? get retryAt =>
      DateTime.tryParse('${box.get(kCloudAutoRetryAtKey)}')?.toLocal();
  bool get pending => box.get(kCloudAutoPendingKey) == true;

  /// The last one is [every] old (or there is none), or a closed day waits.
  bool due(DateTime? lastBackupAt, DateTime now) =>
      pending ||
      lastBackupAt == null ||
      !now.isBefore(lastBackupAt.add(kAutoBackupEvery));

  bool waiting(DateTime now) {
    final r = retryAt;
    return r != null && now.isBefore(r);
  }

  /// When the next automatic attempt makes sense.
  DateTime nextAttempt(DateTime? lastBackupAt, DateTime now) {
    final r = retryAt;
    if (r != null && now.isBefore(r)) return r;
    if (due(lastBackupAt, now)) return now;
    return lastBackupAt!.add(kAutoBackupEvery);
  }

  Future<void> markPending() => box.put(kCloudAutoPendingKey, true);

  Future<void> succeeded() => box.deleteAll(kCloudAutoKeys);

  /// Counts a failure; returns when to try again.
  Future<DateTime> failed(DateTime now) async {
    final n = failures + 1;
    final at = now.add(autoBackupBackoff(n));
    await box.put(kCloudAutoFailuresKey, n);
    await box.put(kCloudAutoRetryAtKey, at.toUtc().toIso8601String());
    return at;
  }
}

/// Decides whether an automatic backup runs, runs it through [run], and
/// keeps the back-off and the iOS background request up to date. Made
/// only while Cloud backup is on (cloud build, iOS).
class AutoCloudBackup {
  AutoCloudBackup({
    required this.isOn,
    required this.status,
    required this.schedule,
    required this.isUploading,
    required this.keyOnDevice,
    required this.run,
    required this.background,
    Future<bool> Function()? shopIsEmpty,
    DateTime Function()? now,
  })  : shopIsEmpty = shopIsEmpty ?? (() async => false),
        _now = now ?? DateTime.now;

  /// The Cloud backup switch.
  final bool Function() isOn;
  final CloudStatusCache status;
  final AutoBackupSchedule schedule;

  /// THE upload slot is taken.
  final bool Function() isUploading;

  /// A saved sign-in and an unlocked key are on this device (Keychain
  /// only, no network).
  final Future<bool> Function() keyOnDevice;

  /// THE upload, as an automatic backup.
  final Future<CloudRunOutcome> Function() run;
  final CloudBackgroundScheduler background;

  /// No orders and no products: nothing worth backing up, and uploading
  /// it could bury a real shop's backups. Local query only.
  final Future<bool> Function() shopIsEmpty;
  final DateTime Function() _now;

  bool _checking = false;
  bool _cancelled = false;

  /// On, subscribed, and not waiting for the user's "restore first?"
  /// answer.
  bool get _eligible => isOn() && status.subscribed && !status.restoreFirst;

  Future<AutoBackupResult> trigger(AutoBackupTrigger t) async {
    if (!_eligible) {
      await _withdraw();
      return AutoBackupResult.ineligible;
    }
    // A closed day is remembered even when something else is running, so
    // it still goes up afterwards.
    if (t == AutoBackupTrigger.closeDay) await schedule.markPending();
    // Two triggers at once (open + resume): the second one waits its turn
    // by not running at all.
    if (_checking || isUploading()) return AutoBackupResult.busy;
    _checking = true;
    try {
      final now = _now();
      if (!schedule.due(status.lastBackupAt, now)) {
        if (t == AutoBackupTrigger.background) await plan();
        return AutoBackupResult.notDue;
      }
      if (schedule.waiting(now)) {
        if (t == AutoBackupTrigger.background) await plan();
        return AutoBackupResult.waiting;
      }
      if (!await keyOnDevice()) {
        await _withdraw();
        return AutoBackupResult.ineligible;
      }
      if (await shopIsEmpty()) return AutoBackupResult.ineligible;
      final outcome = await run();
      switch (outcome) {
        case CloudRunOutcome.ignored:
          return AutoBackupResult.busy;
        case CloudRunOutcome.backedUp:
          await schedule.succeeded();
          await plan();
          return AutoBackupResult.backedUp;
        case CloudRunOutcome.offline:
        case CloudRunOutcome.failed:
        case CloudRunOutcome.notReady:
          await schedule.failed(_now());
          await plan();
          return switch (outcome) {
            CloudRunOutcome.offline => AutoBackupResult.offline,
            CloudRunOutcome.notReady => AutoBackupResult.ineligible,
            _ => AutoBackupResult.failed,
          };
      }
    } finally {
      _checking = false;
    }
  }

  /// Asks iOS for the next background run (or withdraws it when nothing
  /// can run). Local only.
  Future<void> plan() async {
    if (!_eligible) return _withdraw();
    _cancelled = false;
    await background
        .schedule(schedule.nextAttempt(status.lastBackupAt, _now()));
  }

  Future<void> _withdraw() async {
    if (_cancelled) return;
    _cancelled = true;
    await background.cancel();
  }

  /// iOS woke the app: true unless the backup failed.
  Future<bool> onBackgroundWake() async {
    final r = await trigger(AutoBackupTrigger.background);
    return r != AutoBackupResult.failed && r != AutoBackupResult.offline;
  }
}
