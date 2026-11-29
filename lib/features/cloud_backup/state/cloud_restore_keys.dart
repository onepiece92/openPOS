import 'package:hive_flutter/hive_flutter.dart';

import 'package:pos_app/core/providers/hive_provider.dart'
    show Feature, kFeaturesKey;
import 'package:pos_app/features/cloud_backup/state/cloud_controller.dart'
    show kCloudKeychainOwnedKey;
import 'package:pos_app/features/cloud_backup/state/cloud_status.dart';

/// A restore replaces the settings box with the backup's, which carries
/// the Cloud backup state of the device that MADE it: its device id, its
/// sign-in bookkeeping, its switch. None of that belongs here. This
/// captures this device's own before the swap and puts it back after, the
/// way the usage counting switch is kept (usage_counter.dart).

/// Set by the Cloud backup screen while a cloud backup is being restored:
/// once that restore is really in place, it counts as this device's
/// history (see [cloudKeysAfterRestore]'s `restored`).
bool cloudRestoreFromCloud = false;

const _switchKey = '\u0000cloud_switch';
const _fromCloudKey = '\u0000cloud_restore';

/// This device's Cloud backup keys, read just before a restore swaps the
/// files. Null when the settings box is not open.
Map<String, Object?>? cloudKeysBeforeRestore(Box<dynamic>? settings) {
  if (settings == null || !settings.isOpen) return null;
  final features = settings.get(kFeaturesKey);
  return {
    _switchKey:
        features is Map ? features[Feature.cloudBackup.name] as bool? : null,
    kCloudKeychainOwnedKey: settings.get(kCloudKeychainOwnedKey),
    for (final k in kCloudDeviceKeys) k: settings.get(k),
    _fromCloudKey: cloudRestoreFromCloud,
  };
}

/// Writes [before] back into the restored settings box: each key as it
/// was on this device (deleted where it was absent), and the Cloud backup
/// switch as it was. [restored]: the backup is in place (not rejected or
/// rolled back); a cloud backup restored then marks this device's
/// history. Returns whether the switch is on. Never throws.
Future<bool> cloudKeysAfterRestore(
    Box<dynamic>? settings, Map<String, Object?>? before,
    {bool restored = false}) async {
  if (settings == null || before == null || !settings.isOpen) return false;
  try {
    final fromCloud = before[_fromCloudKey] == true;
    for (final e in before.entries) {
      if (e.key == _switchKey || e.key == _fromCloudKey) continue;
      if (settings.get(e.key) == e.value) continue;
      e.value == null
          ? await settings.delete(e.key)
          : await settings.put(e.key, e.value);
    }
    final on = before[_switchKey] as bool?;
    final raw = settings.get(kFeaturesKey);
    final map =
        raw is Map ? Map<String, Object?>.from(raw) : <String, Object?>{};
    if (map[Feature.cloudBackup.name] != on) {
      on == null
          ? map.remove(Feature.cloudBackup.name)
          : map[Feature.cloudBackup.name] = on;
      await settings.put(kFeaturesKey, map);
    }
    if (restored && fromCloud) {
      await settings.put(kCloudDeviceHistoryKey, true);
      await settings.delete(kCloudRestoreFirstKey);
    }
    return on == true;
  } catch (_) {
    return false;
  }
}
