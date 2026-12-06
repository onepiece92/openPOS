import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart' show sha256;

import 'package:pos_app/features/backup/data/snapshot_service.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_controller.dart';

/// An Open POS backup zip as the app's snapshot code writes one, small
/// enough for tests: a manifest and a (dummy) database entry, which is all
/// [SnapshotService.inspectSync] reads. [deviceName] and the UTC date are
/// written as Cloud backup writes them; without a name the manifest is the
/// one a backup on the device has. [padding] random bytes make it bigger.
Uint8List backupZipBytes({
  int schemaVersion = 16,
  DateTime? madeAt,
  String? deviceName = 'Front counter',
  int padding = 20000,
  int seed = 3,
}) {
  final at = madeAt ?? DateTime.utc(2026, 11, 20, 10);
  final manifest = SnapshotManifest(
    formatVersion: SnapshotService.formatVersion,
    schemaVersion: schemaVersion,
    createdAt: at.toLocal(),
    dbBytes: padding,
    hiveBoxes: const [],
    photosIncluded: false,
    deviceName: deviceName,
    createdAtUtc: deviceName == null ? null : at.toUtc(),
  );
  final r = Random(seed);
  final db = Uint8List.fromList(List.generate(padding, (_) => r.nextInt(256)));
  final archive = Archive()
    ..add(ArchiveFile.bytes(SnapshotService.dbEntryName, db))
    ..add(ArchiveFile.string(
        SnapshotService.manifestName, jsonEncode(manifest.toJson())));
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

/// What the app's snapshot provider does for the controller, without a
/// database: writes [bytes] (default: a small backup zip naming the
/// device) into the folder.
Future<File> Function(Directory, String) fakeSnapshot(
        {Uint8List? bytes, void Function(String deviceName)? onMake}) =>
    (dir, device) async {
      onMake?.call(device);
      return File('${dir.path}/pos_backup_test.zip')
        ..writeAsBytesSync(bytes ??
            backupZipBytes(deviceName: device, madeAt: DateTime.now()));
    };

/// The controller's manifest reader over the app's real snapshot code.
Future<CloudZipInfo> inspectBackupZip(File zip) async {
  final m = SnapshotService.inspectSync(zip.path);
  return (
    schemaVersion: m.schemaVersion,
    madeAt: m.madeAt.toLocal(),
    deviceName: m.deviceName,
  );
}

String sha256OfBytes(List<int> bytes) => sha256.convert(bytes).toString();
