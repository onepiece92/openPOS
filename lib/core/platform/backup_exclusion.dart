import 'dart:io';

import 'package:flutter/services.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:path/path.dart' as p;

import 'package:pos_app/core/database/connection/native.dart'
    show databaseFile, kDatabaseFileName;
import 'package:pos_app/features/backup/data/snapshot_providers.dart'
    show kSnapshotHiveBoxes, kReceiptsDirName;

/// Native side: `ios/Runner/AppDelegate.swift`.
const kBackupExclusionChannel = MethodChannel('com.openpos/backup_exclusion');

/// Folder the app keeps its own backups in (see `backupsDir`).
const _kBackupsDirName = 'backups';

/// The on-device files and folders that hold shop data, as absolute paths:
/// the SQLite database with its -wal and -shm, every Hive box file (and its
/// lock), the receipt photos folder and the backups folder. Paths that do not
/// exist yet are included; the native side skips them.
Future<List<String>> appDataPathsForBackupExclusion({
  Directory? documents,
}) async {
  // The database lives in the documents folder; so do the boxes and folders.
  final docs = documents ?? (await databaseFile()).parent;
  final db = p.join(docs.path, kDatabaseFileName);
  return [
    db,
    '$db-wal',
    '$db-shm',
    for (final name in kSnapshotHiveBoxes) ...[
      _boxPath(name, docs),
      '${_boxPath(name, docs).replaceAll(RegExp(r'\.hive$'), '')}.lock',
    ],
    p.join(docs.path, kReceiptsDirName),
    p.join(docs.path, _kBackupsDirName),
  ];
}

String _boxPath(String name, Directory docs) {
  try {
    if (Hive.isBoxOpen(name)) {
      final path = Hive.box<dynamic>(name).path;
      if (path != null) return path;
    }
  } catch (_) {/* fall back to the default location */}
  return p.join(docs.path, '${name.toLowerCase()}.hive');
}

/// Marks the app's data as excluded from iCloud and computer (Finder)
/// device backups. iOS and iPadOS only; on every other platform (Android
/// already opts out in its manifest, macOS is unchanged) this does nothing.
///
/// Call it after the stores are open, and again after a restore or Start
/// fresh: replacing a file creates a new one without the flag. Never
/// throws, never touches the network: it asks the OS to set a file
/// attribute (`isExcludedFromBackup`).
Future<void> excludeAppDataFromBackup({
  bool? isIOS,
  MethodChannel? channel,
  Directory? documents,
}) async {
  if (!(isIOS ?? Platform.isIOS)) return;
  try {
    final paths = await appDataPathsForBackupExclusion(documents: documents);
    await (channel ?? kBackupExclusionChannel)
        .invokeMethod<int>('exclude', {'paths': paths});
  } catch (_) {/* best effort; tried again at the next launch */}
}
