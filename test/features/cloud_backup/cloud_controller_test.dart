import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:pos_app/features/cloud_backup/config.dart';
import 'package:pos_app/features/cloud_backup/data/apple_sign_in.dart';
import 'package:pos_app/features/cloud_backup/data/secure_store.dart';
import 'package:pos_app/features/cloud_backup/data/supabase_lite.dart';
import 'package:pos_app/features/cloud_backup/data/models.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_controller.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_device.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_status.dart';
import 'package:pos_app/features/cloud_backup/state/purchase_sync.dart';

import '../../_support/temp_hive.dart';
import 'cloud_test_support.dart';
import 'fake_supabase.dart';

class Harness {
  Harness({
    String access = 'upload',
    CloudConfig config = kFakeConfig,
    CloudStatusCache? status,
    CloudDevice? device,
    Future<File> Function(Directory, String)? makeSnapshot,
    Future<File> Function(Directory, String)? makeSnapshotNoPhotos,
    int maxBackupBytes = kCloudMaxBackupBytes,
  }) : server = FakeSupabase(access: access) {
    work = Directory.systemTemp.createTempSync('cloud_work');
    api = SupabaseLite(
        config: config,
        client: server.client,
        store: store,
        storeOwned: () => owned);
    sync = CloudPurchaseSync(
      api: api,
      billingFactory: () => billing,
      lastVerifiedAt: () => lastVerified,
      markVerified: (at) async => lastVerified = at,
      now: () => now,
    );
    controller = CloudController(
      api: api,
      store: store,
      sync: sync,
      workDir: () async => work,
      makeSnapshot:
          makeSnapshot ?? fakeSnapshot(bytes: zip, onMake: snapshotDevices.add),
      makeSnapshotNoPhotos: makeSnapshotNoPhotos,
      inspectZip: inspectBackupZip,
      device: device,
      status: status,
      uploadState: uploadState,
      maxBackupBytes: maxBackupBytes,
      keychainOwned: () => owned,
      markKeychainOwned: () async => owned = true,
      schemaVersion: 16,
      apple: apple,
    );
  }

  final FakeSupabase server;
  final apple = FakeAppleSignIn();
  final uploadState = CloudUploadState();
  final store = MemorySecureStore();
  final billing = FakeBilling();

  /// The backup zip "Back up now" uploads: what the app's snapshot code
  /// would write (made now, naming this device).
  final Uint8List zip =
      backupZipBytes(deviceName: 'iPhone or iPad', madeAt: DateTime.now());

  /// The device name each snapshot was asked to carry.
  final snapshotDevices = <String>[];
  late final Directory work;
  late final CloudController controller;
  late final SupabaseLite api;
  late final CloudPurchaseSync sync;
  bool owned = true;
  DateTime? lastVerified;
  DateTime now = DateTime.utc(2026, 11, 27, 9);

  void dispose() {
    controller.dispose();
    sync.dispose();
    if (work.existsSync()) work.deleteSync(recursive: true);
  }

  /// A device already signed in (the session in the store). Nothing else
  /// is needed: there is no key.
  void signedIn() =>
      store.items[CloudSecrets.session] = jsonEncode(server.serverSession());

  /// Puts a backup file on the server under listing id [id], as if another
  /// device had uploaded it. The zip's own manifest and the listing are
  /// set apart, so a test can make them disagree.
  void serve({
    required String id,
    int zipSchema = 16,
    DateTime? madeAt,
    String? zipDevice = 'Back office',
    DateTime? listedAt,
    int? listedSchema,
    Uint8List? bytes,
    bool listSha = true,
    String? listedSha,
    int? listedSize,
    String userId = kFakeUserId,
  }) {
    final file = bytes ??
        backupZipBytes(
            schemaVersion: zipSchema,
            madeAt: madeAt ?? DateTime.utc(2026, 11, 20, 10),
            deviceName: zipDevice);
    final path = '$userId/$id.opcb';
    server.objects[path] = file;
    server.backups.add({
      'id': id,
      'user_id': userId,
      'object_path': path,
      'size_bytes': listedSize ?? file.length,
      'kind': 'manual',
      'device_id': '99999999-9999-4999-8999-999999999999',
      'device_name': 'Old iPad',
      'created_at':
          (listedAt ?? DateTime.utc(2026, 11, 20, 10)).toIso8601String(),
      if (listedSchema != null) 'schema_version': listedSchema,
      if (listSha) 'sha256': listedSha ?? sha256OfBytes(file),
    });
  }
}

Future<void> settle() => Future<void>.delayed(Duration.zero);

const idA = 'aaaaaaaa-0000-4000-8000-00000000000a';
const idB = 'bbbbbbbb-0000-4000-8000-00000000000b';
const otherUser = '0a0b0c0d-2222-4e3f-8a9b-abcdefabcdef';

void main() {
  late Harness h;
  tearDown(() => h.dispose());

  /// Signed in and subscribed: ready, with nothing else to do first.
  Future<void> ready(
      {CloudStatusCache? status, String access = 'upload'}) async {
    h = Harness(status: status, access: access)..signedIn();
    await h.controller.start();
    expect(h.controller.stage, CloudStage.ready);
  }

  group('51c: backup and restore with no key', () {
    test(
        'whole flow: Sign in with Apple, subscribe, back up, list, restore '
        '(bytes identical), sign out erases; no key step anywhere', () async {
      h = Harness(access: 'none');
      await h.controller.start();
      expect(h.server.count, 0, reason: 'nothing before the tap');
      await h.controller.signInWithApple();
      expect(h.apple.shown, 1);
      expect(h.server.paths.first, 'POST /auth/v1/token');
      expect(h.server.appleSignIns.single['provider'], 'apple');
      expect(h.controller.email, '$kFakeAppleSub@privaterelay.appleid.com');
      expect(h.controller.stage, CloudStage.subscribe);
      await h.controller.loadPlans();
      expect(
          [for (final p in h.controller.plans!) p.price], [r'$0.99', r'$9.99']);

      await h.controller.buy(h.controller.plans!.first);
      await settle();
      await settle();
      expect(
          h.billing.bought.single, (CloudConfig.monthlyProductId, kFakeUserId),
          reason: 'appAccountToken = the user id');
      expect(h.server.verifyPurchases, 1);
      // Subscribed: straight to Back up now, the list and Restore.
      expect(h.controller.stage, CloudStage.ready);
      expect(CloudStage.values.map((s) => s.name),
          isNot(anyOf(contains('setPassphrase'), contains('locked'))));

      await h.controller.backUpNow();
      expect(h.controller.error, isNull);
      expect(h.controller.backups, hasLength(1));
      // What is stored is the backup zip itself, as the device made it.
      final stored = h.server.objects.values.single;
      expect(stored, h.zip);
      expect(String.fromCharCodes(stored.sublist(0, 2)), 'PK');
      expect(h.work.listSync(), isEmpty, reason: 'no local copy left');

      // The app chose the id, and sent the schema, the size and the
      // file's SHA-256; the list gives them back.
      final b = h.controller.backups.single;
      final begin = h.server.beginBodies.single;
      expect(begin['backup_id'], b.id);
      expect(begin['schema_version'], 16);
      expect(begin['size_bytes'], h.zip.length);
      expect(begin['sha256'], sha256OfBytes(h.zip));
      expect(b.schemaVersion, 16, reason: 'listed');
      expect(b.sha256, sha256OfBytes(h.zip), reason: 'listed');
      expect(h.server.objects.keys.single, '$kFakeUserId/${b.id}.opcb');

      final got = await h.controller.download(b);
      expect(got!.zip.readAsBytesSync(), h.zip);
      expect(got.dateMismatch, isFalse);
      expect(got.deviceName, 'iPhone or iPad');
      await h.controller.discard(got.zip);
      expect(h.work.listSync(), isEmpty);

      // Nothing but the sign-in was ever kept, and no key was ever asked
      // of the server.
      expect(h.store.items.keys, [CloudSecrets.session]);
      expect(h.server.paths.where((p) => p.contains('key_envelopes')), isEmpty);

      await h.controller.signOut();
      expect(h.store.items, isEmpty);
      expect(h.controller.stage, CloudStage.signedOut);
      expect(h.server.paths.last, 'POST /auth/v1/logout');
    });

    test(
        'a new device: signing in with Apple alone lists and restores the '
        'backups', () async {
      h = Harness();
      h.serve(id: idA, listedSchema: 16);
      await h.controller.start();
      expect(h.controller.stage, CloudStage.signedOut);
      await h.controller.signInWithApple();
      expect(h.controller.stage, CloudStage.ready);
      expect(h.controller.backups.single.id, idA);
      final got = await h.controller.download(h.controller.backups.single);
      expect(got, isNotNull);
      expect(got!.zip.readAsBytesSync(),
          h.server.objects['$kFakeUserId/$idA.opcb']);
      expect(got.deviceName, 'Back office', reason: "the zip's own manifest");
      expect(got.madeAt.toUtc(), DateTime.utc(2026, 11, 20, 10));
      expect(h.store.items.keys, [CloudSecrets.session]);
      await h.controller.discard(got.zip);
    });

    test("the snapshot is asked to carry this device's name", () async {
      await ready();
      await h.controller.backUpNow();
      expect(h.snapshotDevices, ['iPhone or iPad']);
      expect(h.server.beginBodies.single['device_name'], 'iPhone or iPad');
    });

    test('a key left in the Keychain by a test build is removed at start',
        () async {
      h = Harness()..signedIn();
      h.store.items[CloudSecrets.legacyMasterKey] = '{"mk":"AAAA"}';
      await h.controller.start();
      expect(h.controller.stage, CloudStage.ready);
      expect(h.store.items.keys, [CloudSecrets.session]);
    });

    test('begin-upload answering with another id: aborted, nothing stored',
        () async {
      await ready();
      const swapped = 'cccccccc-0000-4000-8000-00000000000c';
      h.server.ticketId = (_) => swapped;
      expect(await h.controller.backUpNow(firstUpload: true), isFalse);
      expect(h.controller.error, kCloudUploadMismatch);
      expect(h.server.aborted, [swapped]);
      expect(h.server.objects, isEmpty, reason: 'nothing uploaded');
      expect(h.server.backups, isEmpty);
      expect(h.server.pendingCount, 0);
      expect(h.work.listSync(), isEmpty);
      // The app's id was sent, with the schema.
      expect(h.server.beginBodies.single['backup_id'], isNot(swapped));
      expect(h.server.beginBodies.single['schema_version'], 16);
    });

    test(
        "begin-upload answering with a path outside this account's folder: "
        'aborted, nothing uploaded', () async {
      await ready();
      h.server.ticketPath = (p) => p.replaceFirst(kFakeUserId, otherUser);
      expect(await h.controller.backUpNow(firstUpload: true), isFalse);
      expect(h.controller.error, kCloudUploadMismatch);
      expect(h.server.objects, isEmpty);
      expect(h.server.aborted, hasLength(1));
      expect(h.work.listSync(), isEmpty);
    });

    test('backup ids are fresh v4 UUIDs for every upload', () async {
      await ready();
      await h.controller.backUpNow(firstUpload: true);
      await h.controller.backUpNow();
      final ids = [for (final b in h.server.beginBodies) b['backup_id']];
      expect(ids.toSet(), hasLength(2));
      final v4 = RegExp(
          r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$');
      for (final id in ids) {
        expect(v4.hasMatch(id as String), isTrue);
      }
    });

    test(
        'the missing-backups hint: this device backed up after the newest '
        'listed backup', () async {
      final status = CloudStatusCache(await openTempSettingsBox());
      await ready(status: status);
      // Nothing backed up here yet: no hint.
      expect(h.controller.missingNewerBackups, isFalse);
      await h.controller.backUpNow(firstUpload: true);
      expect(h.controller.missingNewerBackups, isFalse,
          reason: 'the listed backup is newer than its snapshot start');
      // The server drops this device's newest and lists only an old one.
      h.server.backups.clear();
      h.serve(id: idA);
      await h.controller.refresh();
      expect(h.controller.missingNewerBackups, isTrue);
      expect(kCloudMissingBackups,
          'Newer backups from this device are missing from the list.');
      // An empty list shows it too.
      h.server.backups.clear();
      await h.controller.refresh();
      expect(h.controller.missingNewerBackups, isTrue);
      // A clock a few minutes ahead of the server's does not.
      await status.backedUp(DateTime.utc(2026, 11, 20, 10, 5));
      h.serve(id: idB);
      await h.controller.refresh();
      expect(h.controller.missingNewerBackups, isFalse);
    });
  });

  group('51c: restore checks', () {
    test(
        'sha256 mismatch: "This backup is damaged and can\'t be restored.", '
        'the file deleted', () async {
      await ready();
      await h.controller.backUpNow();
      final b = h.controller.backups.single;
      // One byte of the stored file changes (damage at rest or on the way).
      final path = h.server.objects.keys.single;
      final bad = Uint8List.fromList(h.server.objects[path]!);
      bad[bad.length ~/ 2] ^= 0x01;
      h.server.objects[path] = bad;
      final before = h.server.count;
      expect(await h.controller.download(b), isNull);
      expect(h.controller.error, kCloudDamaged);
      expect(kCloudDamaged, "This backup is damaged and can't be restored.");
      expect(h.server.count, greaterThan(before), reason: 'it was fetched');
      expect(h.work.listSync(), isEmpty, reason: 'the download is deleted');
      // Put right, it restores.
      h.server.objects[path] = h.zip;
      final got = await h.controller.download(b);
      expect(got!.zip.readAsBytesSync(), h.zip);
      await h.controller.discard(got.zip);
    });

    test('a truncated download is refused the same way', () async {
      await ready();
      await h.controller.backUpNow();
      final path = h.server.objects.keys.single;
      h.server.objects[path] =
          Uint8List.fromList(h.zip.sublist(0, h.zip.length - 100));
      expect(await h.controller.download(h.controller.backups.single), isNull);
      expect(h.controller.error, kCloudDamaged);
      expect(h.work.listSync(), isEmpty);
    });

    test("another backup's bytes under this id do not match its sha256",
        () async {
      await ready();
      h.serve(id: idA, madeAt: DateTime.utc(2026, 11, 20, 10));
      h.serve(id: idB, madeAt: DateTime.utc(2026, 11, 19, 10));
      h.server.objects['$kFakeUserId/$idA.opcb'] =
          h.server.objects['$kFakeUserId/$idB.opcb']!;
      await h.controller.refresh();
      final a = h.controller.backups.firstWhere((x) => x.id == idA);
      expect(await h.controller.download(a), isNull);
      expect(h.controller.error, kCloudDamaged);
      expect(h.work.listSync(), isEmpty);
    });

    test('the listed sha256 matches but the file is not a backup: damaged',
        () async {
      await ready();
      h.serve(id: idA, bytes: Uint8List.fromList(List.filled(500, 7)));
      await h.controller.refresh();
      expect(await h.controller.download(h.controller.backups.single), isNull);
      expect(h.controller.error, kCloudDamaged);
      expect(h.work.listSync(), isEmpty);
    });

    test(
        'no sha256 listed: refused before any download, even when the file '
        'is a good backup', () async {
      await ready();
      h.serve(id: idA, listSha: false);
      await h.controller.refresh();
      expect(h.controller.backups.single.sha256, isNull);
      final before = h.server.count;
      expect(await h.controller.download(h.controller.backups.single), isNull);
      expect(h.controller.error, kCloudOldBackup);
      expect(h.server.count, before, reason: 'not a request, not a byte');
      expect(h.work.listSync(), isEmpty);
    });

    test(
        'an old encrypted backup (no sha256 listed) is refused before any '
        'download', () async {
      await ready();
      h.serve(
          id: idA,
          listSha: false,
          bytes: Uint8List.fromList(
              [...'OPCB'.codeUnits, 2, ...List.filled(900, 9)]));
      await h.controller.refresh();
      final before = h.server.count;
      expect(await h.controller.download(h.controller.backups.single), isNull);
      expect(h.controller.error, kCloudOldBackup);
      expect(
          kCloudOldBackup,
          'This backup was made by a test version of Open POS and can\'t be '
          'restored. Delete it and back up again.');
      expect(h.server.count, before);
      expect(h.work.listSync(), isEmpty);
    });

    test(
        'a file longer than the listed size is refused, even when its '
        'sha256 is the listed one', () async {
      await ready();
      // A good backup, and its own SHA-256 in the list: only the size the
      // list gives is smaller than what the server sends.
      final big = backupZipBytes(padding: 60000);
      h.serve(id: idA, bytes: big, listedSize: big.length - 1000);
      await h.controller.refresh();
      expect(await h.controller.download(h.controller.backups.single), isNull);
      expect(h.controller.error, kCloudDamaged);
      expect(h.work.listSync(), isEmpty, reason: 'the download is deleted');
    });

    test(
        'a file shorter than the listed size is refused, even when its '
        'sha256 is the listed one', () async {
      await ready();
      final file = backupZipBytes();
      h.serve(id: idA, bytes: file, listedSize: file.length + 1);
      await h.controller.refresh();
      expect(await h.controller.download(h.controller.backups.single), isNull);
      expect(h.controller.error, kCloudDamaged);
      expect(h.work.listSync(), isEmpty);
    });

    test('a listed size of zero or over the 250 MB limit: no download',
        () async {
      await ready();
      h.serve(id: idA, listedSize: 0);
      h.serve(id: idB, listedSize: kCloudMaxBackupBytes + 1);
      await h.controller.refresh();
      final before = h.server.count;
      for (final b in h.controller.backups) {
        expect(await h.controller.download(b), isNull);
        expect(h.controller.error, kCloudDamaged);
      }
      expect(h.server.count, before, reason: 'not a request, not a byte');
    });

    test(
        "the zip's own manifest says a newer schema: kCloudNewerBackup, the "
        'file deleted', () async {
      await ready();
      // The listing says 16 (or nothing); the file itself says 99.
      h.serve(id: idA, zipSchema: 99, listedSchema: 16);
      await h.controller.refresh();
      final before = h.server.count;
      expect(await h.controller.download(h.controller.backups.single), isNull);
      expect(h.controller.error, kCloudNewerBackup);
      expect(h.server.count, greaterThan(before), reason: 'it was fetched');
      expect(h.work.listSync(), isEmpty, reason: 'the zip is deleted');
    });

    test('a listing with a newer schema is refused with no download', () async {
      await ready();
      h.serve(id: idA, listedSchema: 17);
      await h.controller.refresh();
      final before = h.server.count;
      expect(await h.controller.download(h.controller.backups.single), isNull);
      expect(h.controller.error, kCloudNewerBackup);
      expect(h.server.count, before, reason: 'not a request, not a byte');
    });

    test(
        "the manifest's date outside listed - 2 h .. listed + 10 min: "
        'dateMismatch', () async {
      await ready();
      final listed = DateTime.utc(2026, 11, 20, 10);
      final cases = <(String, DateTime, bool)>[
        (
          'a0000001-0000-4000-8000-000000000001',
          listed.subtract(const Duration(hours: 1)),
          false
        ),
        (
          'a0000001-0000-4000-8000-000000000002',
          listed.subtract(const Duration(hours: 1, minutes: 59)),
          false
        ),
        (
          'a0000001-0000-4000-8000-000000000003',
          listed.add(const Duration(minutes: 9)),
          false
        ),
        (
          'a0000001-0000-4000-8000-000000000004',
          listed.subtract(const Duration(days: 3)),
          true
        ),
        (
          'a0000001-0000-4000-8000-000000000006',
          listed.subtract(const Duration(hours: 2, minutes: 1)),
          true
        ),
        (
          'a0000001-0000-4000-8000-000000000005',
          listed.add(const Duration(minutes: 11)),
          true
        ),
      ];
      for (final (id, made, _) in cases) {
        h.serve(id: id, madeAt: made, listedAt: listed);
      }
      await h.controller.refresh();
      for (final (id, made, mismatch) in cases) {
        final got = await h.controller
            .download(h.controller.backups.firstWhere((b) => b.id == id));
        expect(got!.dateMismatch, mismatch, reason: '$made');
        expect(got.madeAt.toUtc(), made);
        expect(got.deviceName, 'Back office');
        await h.controller.discard(got.zip);
      }
    });

    test('an older backup listed with a fresh date: dateMismatch', () async {
      await ready();
      // The backup is genuine, but it was made 20 hours before the date
      // the server now lists for it.
      final listed = DateTime.now().toUtc();
      final made = DateTime.fromMillisecondsSinceEpoch(
          listed.subtract(const Duration(hours: 20)).millisecondsSinceEpoch,
          isUtc: true);
      h.serve(id: idA, madeAt: made, listedAt: listed);
      await h.controller.refresh();
      expect(h.controller.missingNewerBackups, isFalse,
          reason: 'no local history: only the date can show it');
      final got = await h.controller.download(h.controller.backups.single);
      expect(got!.dateMismatch, isTrue);
      expect(got.madeAt.toUtc(), made);
      await h.controller.discard(got.zip);
    });

    test(
        'a manifest with no device name (a zip made by the on-device '
        'backup): deviceName is null, the date still read', () async {
      await ready();
      h.serve(id: idA, zipDevice: null, madeAt: DateTime.now());
      h.server.backups.single['created_at'] =
          DateTime.now().toUtc().toIso8601String();
      await h.controller.refresh();
      final got = await h.controller.download(h.controller.backups.single);
      expect(got!.deviceName, isNull);
      expect(got.dateMismatch, isFalse);
      await h.controller.discard(got.zip);
    });
  });

  group("51c: another account's backups are out of reach (fake server)", () {
    /// Account A (the fake user) has one backup; then account B signs in
    /// on this device with its own, valid session.
    Future<RemoteBackup> asB() async {
      await ready();
      await h.controller.backUpNow();
      final a = h.controller.backups.single;
      await h.controller.signOut();
      h.apple.sub = '000777.another.0001';
      await h.controller.signInWithApple();
      expect(h.api.userId, isNot(kFakeUserId));
      expect(h.controller.stage, CloudStage.ready);
      return a;
    }

    test("B's list does not show A's backup", () async {
      final a = await asB();
      expect(h.controller.backups, isEmpty);
      expect(h.controller.usedBytes, 0);
      expect(h.server.backups.single['id'], a.id, reason: 'A still has it');
    });

    test("B gets no download for A's backup id", () async {
      final a = await asB();
      expect(await h.controller.download(a), isNull);
      expect(h.controller.error, 'Backup not found.');
      expect(h.server.foreignDownloadsRefused, 1);
      expect(h.work.listSync(), isEmpty);
      expect(
          h.server.paths
              .where((p) => p.startsWith('GET /storage/v1/object/download')),
          isEmpty,
          reason: 'no file request was ever made');
    });

    test("B cannot start an upload with A's backup id", () async {
      final a = await asB();
      await expectLater(
          h.api.invoke('begin-upload', {
            'size_bytes': 10,
            'kind': 'manual',
            'backup_id': a.id,
            'schema_version': 16,
            'sha256': sha256OfBytes([1]),
            'device_id': '11111111-aaaa-4bbb-8ccc-000000000001',
          }),
          throwsA(isA<CloudApiException>()
              .having((e) => e.code, 'code', 'backup_id_taken')));
      expect(h.server.pendingCount, 0);
      expect(h.server.objects.keys.single, a.objectPath);
    });

    test("B cannot delete A's backup", () async {
      final a = await asB();
      await h.controller.deleteBackup(a);
      expect(h.controller.error, 'Backup not found.');
      expect(h.server.backups.single['id'], a.id);
      expect(h.server.objects.containsKey(a.objectPath), isTrue);
    });

    test("B's own backup goes to B's own folder", () async {
      final a = await asB();
      await h.controller.backUpNow();
      expect(h.controller.error, isNull);
      final mine = h.controller.backups.single;
      expect(mine.id, isNot(a.id));
      expect(h.server.objects.keys,
          containsAll([a.objectPath, '${h.api.userId}/${mine.id}.opcb']));
    });
  });

  group('start', () {
    test('no anon key: not configured, and no request', () async {
      h = Harness(
          config: const CloudConfig(supabaseUrl: kFakeUrl, anonKey: ''));
      await h.controller.start();
      expect(h.controller.stage, CloudStage.notConfigured);
      expect(h.server.count, 0);
      expect(h.store.reads, 0);
    });

    test('nobody signed in: signed out, no request', () async {
      h = Harness();
      await h.controller.start();
      expect(h.controller.stage, CloudStage.signedOut);
      expect(h.server.count, 0);
    });

    test('a reinstall erases Keychain items an earlier install left', () async {
      h = Harness()
        ..owned = false
        ..signedIn();
      await h.controller.start();
      expect(h.store.items, isEmpty);
      expect(h.controller.stage, CloudStage.signedOut);
      expect(h.server.count, 0);
    });
  });

  group('entitlement states (my_access)', () {
    test('none: subscribe', () async {
      h = Harness(access: 'none')..signedIn();
      await h.controller.start();
      expect(h.controller.stage, CloudStage.subscribe);
    });

    test('upload: ready at once, nothing to set up', () async {
      h = Harness()..signedIn();
      await h.controller.start();
      expect(h.controller.stage, CloudStage.ready);
      expect(h.server.paths, [
        'POST /rest/v1/rpc/my_access',
        'POST /functions/v1/list-backups',
      ]);
    });

    test('lapsed (read): ready, restore only; Back up now does nothing',
        () async {
      h = Harness(access: 'read')..signedIn();
      h.serve(id: idA);
      await h.controller.start();
      expect(h.controller.stage, CloudStage.ready);
      expect(h.controller.access.canUpload, isFalse);
      expect(h.controller.access.canRestore, isTrue);
      final before = h.server.count;
      await h.controller.backUpNow();
      expect(h.server.count, before, reason: 'no upload attempt');
      expect(h.controller.error, kCloudNeedsSubscription);
      final got = await h.controller.download(h.controller.backups.single);
      expect(got, isNotNull, reason: 'restore still works');
      await h.controller.discard(got!.zip);
    });

    test('the server unreachable: unreachable with Try again', () async {
      h = Harness()..signedIn();
      h.server.deleted = true; // every authed call 401s
      h.server.expireNextToken = false;
      await h.controller.start();
      expect(h.controller.stage, CloudStage.unreachable);
      expect(h.controller.error, isNotNull);
    });
  });

  test('Restore purchases sends the transaction to verify-purchase', () async {
    h = Harness(access: 'none')..signedIn();
    await h.controller.start();
    await h.controller.restorePurchases();
    await settle();
    await settle();
    expect(h.server.verifyPurchases, 1);
    expect(h.controller.stage, CloudStage.ready);
  });

  group('Sign in with Apple', () {
    test('closing the Apple sheet: no error, no request, still signed out',
        () async {
      h = Harness();
      await h.controller.start();
      h.apple.cancel();
      await h.controller.signInWithApple();
      expect(h.apple.shown, 1);
      expect(h.controller.stage, CloudStage.signedOut);
      expect(h.controller.error, isNull);
      expect(h.controller.busy, isFalse);
      expect(h.server.count, 0);
      expect(h.store.items, isEmpty);
    });

    test('a second tap while signing in does nothing', () async {
      h = Harness();
      await h.controller.start();
      h.apple.hold = Completer<void>();
      final first = h.controller.signInWithApple();
      await settle();
      expect(h.controller.busy, isTrue);
      await h.controller.signInWithApple();
      expect(h.apple.shown, 1);
      h.apple.hold!.complete();
      await first;
      expect(h.controller.busy, isFalse);
      expect(h.server.appleSignIns, hasLength(1));
    });

    test('Apple fails: a short message, still signed out', () async {
      h = Harness();
      await h.controller.start();
      h.apple.fail();
      await h.controller.signInWithApple();
      expect(h.controller.stage, CloudStage.signedOut);
      expect(h.controller.error, kCloudAppleFailed);
      expect(h.server.count, 0);
    });

    test(
        "Apple's unknown error (no Apple ID on the device, no entitlement) "
        'is a failure, not a silent cancel', () async {
      h = Harness();
      await h.controller.start();
      h.apple.next = const AppleSignInFailed('unknown');
      await h.controller.signInWithApple();
      expect(h.controller.stage, CloudStage.signedOut);
      expect(h.controller.error, kCloudAppleFailed);
      expect(h.server.count, 0);
    });

    test('offline after the sheet: the usual offline message', () async {
      h = Harness();
      await h.controller.start();
      h.server.offline = true;
      await h.controller.signInWithApple();
      expect(h.controller.stage, CloudStage.signedOut);
      expect(h.controller.error, kCloudOffline);
      expect(h.store.items.containsKey(CloudSecrets.session), isFalse);
    });

    test(
        'the same Apple ID on a new device: the same account, ready at once; '
        'another Apple ID is another account', () async {
      h = Harness();
      h.serve(id: idA);
      await h.controller.start();
      await h.controller.signInWithApple();
      expect(h.api.userId, kFakeUserId);
      expect(h.controller.stage, CloudStage.ready);
      expect(h.controller.backups.single.id, idA);

      await h.controller.signOut();
      h.apple.sub = '000777.another.0001';
      await h.controller.signInWithApple();
      expect(h.api.userId, isNot(kFakeUserId));
      expect(h.controller.stage, CloudStage.ready);
      expect(h.controller.backups, isEmpty,
          reason: "another account never sees the first one's backups");
    });
  });

  group('delete account', () {
    Future<void> ready() async {
      h = Harness()..signedIn();
      await h.controller.start();
      await h.controller.backUpNow();
      expect(h.server.backups, hasLength(1));
    }

    /// What must be untouched after a refused deletion.
    Future<void> intact(Map<String, String> before, int requests) async {
      expect(h.server.count, requests, reason: 'no request at all');
      expect(h.server.deleteBodies, isEmpty);
      expect(h.server.deleted, isFalse);
      expect(h.server.backups, hasLength(1));
      expect(h.store.items, before, reason: 'the session is intact');
      expect(h.controller.stage, CloudStage.ready);
      expect(h.controller.accountDeleted, isFalse);
      expect(h.controller.busy, isFalse);
    }

    test(
        'Apple again, the matching token always signs in again (fresh), '
        'then the server erases with the Apple code', () async {
      await ready();
      final before = h.server.count;
      await h.controller.deleteAccount();
      expect(h.apple.shown, 1);
      expect(h.server.paths.sublist(before), [
        'POST /auth/v1/token', // id_token: a fresh sign-in, same account
        'POST /functions/v1/delete-account',
      ]);
      expect(h.server.deleteBodies.single,
          {'apple_authorization_code': 'apple-code-1'});
      expect(h.server.deleted, isTrue);
      expect(h.server.backups, isEmpty);
      expect(h.store.items, isEmpty);
      expect(h.controller.accountDeleted, isTrue);
      expect(h.controller.stage, CloudStage.signedOut);
      expect(h.controller.error, isNull);
    });

    test('just signed in: still a fresh sign-in first, then delete-account',
        () async {
      h = Harness();
      await h.controller.start();
      await h.controller.signInWithApple();
      expect(h.api.session!.appleSub, kFakeAppleSub,
          reason: "kept with the session, from GoTrue's identities");
      final before = h.server.count;
      await h.controller.deleteAccount();
      expect(h.apple.shown, 2);
      expect(h.server.paths.sublist(before),
          ['POST /auth/v1/token', 'POST /functions/v1/delete-account']);
      expect(h.server.deleteBodies.single,
          {'apple_authorization_code': 'apple-code-2'});
      expect(h.server.deleted, isTrue);
      expect(h.controller.accountDeleted, isTrue);
    });

    test('Apple sheet closed: nothing sent, nothing changes, "not deleted"',
        () async {
      await ready();
      final store = Map.of(h.store.items), n = h.server.count;
      h.apple.cancel();
      await h.controller.deleteAccount();
      expect(h.controller.error, kCloudNotDeleted);
      await intact(store, n);
    });

    test("Apple's unknown (a dismissed sheet on some iOS): not deleted",
        () async {
      await ready();
      final store = Map.of(h.store.items), n = h.server.count;
      h.apple.next = const AppleSignInFailed('unknown');
      await h.controller.deleteAccount();
      expect(h.controller.error, kCloudNotDeleted);
      await intact(store, n);
    });

    test(
        'a session that does not know its Apple ID: "sign out and sign in '
        'again", nothing sent', () async {
      h = Harness()..signedIn();
      final saved = jsonDecode(h.store.items[CloudSecrets.session]!)
          as Map<String, dynamic>
        ..remove('apple_sub');
      h.store.items[CloudSecrets.session] = jsonEncode(saved);
      await h.controller.start();
      await h.controller.backUpNow();
      final store = Map.of(h.store.items), n = h.server.count;
      await h.controller.deleteAccount();
      expect(h.controller.error, kCloudDeleteSignInAgain);
      await intact(store, n);
    });

    test(
        'the fresh sign-in comes back as another account: no delete '
        'request, the session is put back', () async {
      await ready();
      final store = Map.of(h.store.items);
      h.server.appleUsers[kFakeAppleSub] =
          '22222222-3333-4444-5555-666666666666';
      final before = h.server.count;
      await h.controller.deleteAccount();
      expect(h.controller.error, kCloudDeleteNotConfirmed);
      expect(h.server.paths.sublist(before), ['POST /auth/v1/token']);
      expect(h.server.deleteBodies, isEmpty);
      expect(h.server.deleted, isFalse);
      expect(h.api.userId, kFakeUserId);
      expect(h.store.items, store, reason: 'the session as it was');
      expect(h.controller.accountDeleted, isFalse);
    });

    test('the Apple sheet fails: nothing sent, try again', () async {
      await ready();
      final store = Map.of(h.store.items), n = h.server.count;
      h.apple.fail();
      await h.controller.deleteAccount();
      expect(h.controller.error, kCloudAppleFailed);
      await intact(store, n);
    });

    test(
        'a different Apple ID: checked on the device, zero requests, '
        'the session intact', () async {
      await ready();
      final store = Map.of(h.store.items), n = h.server.count;
      h.apple.sub = '000777.another.0001';
      await h.controller.deleteAccount();
      expect(h.controller.error, kCloudOtherAppleId);
      expect(h.server.appleUsers.keys, isNot(contains('000777.another.0001')),
          reason: 'no account was made for it');
      await intact(store, n);
    });
  });

  test('eraseCloudLocalState: Keychain items and the work folder go', () async {
    h = Harness()..signedIn();
    File('${h.work.path}/pos_backup_pending.zip').writeAsBytesSync([1]);
    await eraseCloudLocalState(store: h.store, workDir: () async => h.work);
    expect(h.store.items, isEmpty);
    expect(h.work.existsSync(), isFalse);
    expect(h.server.count, 0, reason: 'server data is not touched');
  });

  group('verify-purchase from the device (renewal fallback)', () {
    final jws = PurchaseEvent(CloudConfig.monthlyProductId, 'h.p.s');

    test('signed out: the store is never touched', () async {
      h = Harness();
      h.billing.entitlement = jws;
      await h.sync.start();
      expect(h.billing.entitlementReads, 0);
      expect(h.server.count, 0);
    });

    test('app start sends the newest entitlement, at most once a day',
        () async {
      h = Harness()..signedIn();
      h.billing.entitlement =
          PurchaseEvent(CloudConfig.yearlyProductId, 'h.p.s', renewal: 'r.e.n');
      await h.sync.start();
      expect(h.server.verifyPurchases, 1);
      expect(h.server.verifyBodies.single, {
        'platform': 'apple',
        'product_id': CloudConfig.yearlyProductId,
        'receipt': 'h.p.s',
        'renewal': 'r.e.n',
      });
      expect(h.lastVerified, h.now);

      h.now = h.now.add(const Duration(hours: 23));
      await h.sync.start();
      expect(h.server.verifyPurchases, 1, reason: 'same day: skipped');

      h.now = h.now.add(const Duration(hours: 2));
      await h.sync.start();
      expect(h.server.verifyPurchases, 2, reason: 'a day later: sent');
    });

    test('nothing in the store: nothing sent', () async {
      h = Harness()..signedIn();
      await h.sync.start();
      expect(h.billing.entitlementReads, 1);
      expect(h.server.verifyPurchases, 0);
    });

    test('every Transaction.updates event is sent, whatever the day', () async {
      h = Harness()..signedIn();
      h.lastVerified = h.now; // the daily check already ran
      await h.sync.start();
      expect(h.server.verifyPurchases, 0);
      h.billing.emit(jws);
      await settle();
      await settle();
      h.billing.emit(jws);
      await settle();
      await settle();
      expect(h.server.verifyPurchases, 2);
      expect(h.server.verifyBodies.first.containsKey('renewal'), isFalse);
    });

    test('Restore purchases always sends', () async {
      h = Harness()..signedIn();
      h.lastVerified = h.now;
      h.billing.entitlement = jws;
      await h.controller.start();
      await h.controller.restorePurchases();
      await settle();
      expect(h.billing.restores, 1);
      expect(h.server.verifyPurchases, greaterThanOrEqualTo(1));
    });

    test('a renewal verified in the background refreshes the controller',
        () async {
      h = Harness(access: 'none')..signedIn();
      await h.controller.start();
      expect(h.controller.stage, CloudStage.subscribe);
      await h.sync.start();
      h.billing.emit(jws); // verify-purchase makes access "upload"
      for (var i = 0; i < 6; i++) {
        await settle();
      }
      expect(h.controller.stage, CloudStage.ready);
    });
  });
}
