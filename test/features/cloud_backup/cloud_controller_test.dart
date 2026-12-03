import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:pos_app/features/cloud_backup/config.dart';
import 'package:pos_app/features/cloud_backup/crypto/backup_crypto.dart';
import 'package:pos_app/features/cloud_backup/crypto/envelope.dart';
import 'package:pos_app/features/cloud_backup/crypto/errors.dart';
import 'package:pos_app/features/cloud_backup/crypto/kdf.dart';
import 'package:pos_app/features/cloud_backup/data/apple_sign_in.dart';
import 'package:pos_app/features/cloud_backup/data/secure_store.dart';
import 'package:pos_app/features/cloud_backup/data/supabase_lite.dart';
import 'package:pos_app/features/cloud_backup/data/models.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_controller.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_device.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_status.dart';
import 'package:pos_app/features/cloud_backup/state/purchase_sync.dart';

import '../../_support/temp_hive.dart';
import 'fake_supabase.dart';

/// The zip "Back up now" encrypts: stands in for the app's snapshot.
Uint8List fakeZip() {
  final r = Random(3);
  return Uint8List.fromList(List.generate(150000, (_) => r.nextInt(256)));
}

class Harness {
  Harness({
    String access = 'upload',
    CloudConfig config = kFakeConfig,
    CloudStatusCache? status,
    CloudDevice? device,
    Future<File> Function(Directory)? makeSnapshot,
    Future<File> Function(Directory)? makeSnapshotNoPhotos,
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
      makeSnapshot: makeSnapshot ??
          (dir) async => File('${dir.path}/snap.zip')..writeAsBytesSync(zip),
      makeSnapshotNoPhotos: makeSnapshotNoPhotos,
      device: device,
      status: status,
      uploadState: uploadState,
      maxBackupBytes: maxBackupBytes,
      keychainOwned: () => owned,
      markKeychainOwned: () async => owned = true,
      schemaVersion: 16,
      keys: const KeyManager(newParams: KdfParams.testing),
      apple: apple,
    );
  }

  final FakeSupabase server;
  final apple = FakeAppleSignIn();
  final uploadState = CloudUploadState();
  final store = MemorySecureStore();
  final billing = FakeBilling();
  final zip = fakeZip();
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

  /// A device already signed in (the session in the store).
  void signedIn() =>
      store.items[CloudSecrets.session] = jsonEncode(server.serverSession());

  /// Signed in with [masterKey] cached on this device.
  Future<void> signedInWithKey(Uint8List masterKey,
      {String userId = kFakeUserId}) async {
    signedIn();
    store.items[CloudSecrets.masterKey] =
        await cachedKeyEntry(masterKey, userId: userId);
  }

  Future<NewKeys> envelopeOnServer() async {
    final k = await const KeyManager(newParams: KdfParams.testing)
        .createKeys('a good passphrase');
    server.envelope = {'user_id': kFakeUserId, ...k.envelope.toJson()};
    return k;
  }
}

Future<void> settle() => Future<void>.delayed(Duration.zero);

void main() {
  late Harness h;
  tearDown(() => h.dispose());

  group('M2: a restore gets the backup that was chosen', () {
    /// Signed in, unlocked, ready; returns the master key.
    Future<Uint8List> ready({CloudStatusCache? status}) async {
      h = Harness(status: status);
      final k = await h.envelopeOnServer();
      await h.signedInWithKey(k.masterKey);
      await h.controller.start();
      expect(h.controller.stage, CloudStage.ready);
      return k.masterKey;
    }

    /// Puts an .opcb made here (not by backUpNow) on the server under
    /// listing id [id]. The file's own ids and meta are the arguments.
    Future<void> serve(
      Uint8List mk, {
      required String id,
      String userInFile = kFakeUserId,
      String? backupInFile,
      int sealedSchema = 16,
      DateTime? sealedAt,
      DateTime? listedAt,
      int? listedSchema,
    }) async {
      final tmp = Directory.systemTemp.createTempSync('m2_serve');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final src = File('${tmp.path}/z.zip')..writeAsBytesSync(h.zip);
      final enc = File('${tmp.path}/z.opcb');
      await const BackupCrypto().encryptFile(
          src: src,
          dest: enc,
          masterKey: mk,
          userId: userInFile,
          backupId: backupInFile ?? id,
          schemaVersion: sealedSchema,
          deviceName: 'Back office',
          now: sealedAt ?? DateTime.utc(2026, 11, 20, 10));
      final path = '$kFakeUserId/$id.opcb';
      h.server.objects[path] = enc.readAsBytesSync();
      h.server.backups.add({
        'id': id,
        'object_path': path,
        'size_bytes': enc.lengthSync(),
        'kind': 'manual',
        'device_id': '99999999-9999-4999-8999-999999999999',
        'device_name': 'Old iPad',
        'created_at':
            (listedAt ?? DateTime.utc(2026, 11, 20, 10)).toIso8601String(),
        if (listedSchema != null) 'schema_version': listedSchema,
      });
    }

    const idA = 'aaaaaaaa-0000-4000-8000-00000000000a';
    const idB = 'bbbbbbbb-0000-4000-8000-00000000000b';

    test("backup B's bytes served under A's id are refused", () async {
      await ready();
      await h.controller.backUpNow(firstUpload: true);
      await h.controller.backUpNow();
      expect(h.server.backups, hasLength(2));
      final a = h.server.backups[0], b = h.server.backups[1];
      // The server hands back B (a real backup of this account, under
      // this key) when A is asked for.
      h.server.objects[a['object_path'] as String] =
          h.server.objects[b['object_path'] as String]!;
      final listedA = h.controller.backups.firstWhere((x) => x.id == a['id']);
      expect(await h.controller.download(listedA), isNull);
      expect(h.controller.error,
          "This file isn't the backup you chose. Nothing was restored.");
      expect(h.work.listSync(), isEmpty, reason: 'no plaintext left');
      // B itself still restores.
      final listedB = h.controller.backups.firstWhere((x) => x.id == b['id']);
      final got = await h.controller.download(listedB);
      expect(got!.zip.readAsBytesSync(), h.zip);
      await h.controller.discard(got.zip);
    });

    test('a file from another account is refused', () async {
      final mk = await ready();
      // Same key, same backup id, another account's uid in the file.
      await serve(mk,
          id: idA, userInFile: '0a0b0c0d-2222-4e3f-8a9b-abcdefabcdef');
      await h.controller.refresh();
      expect(await h.controller.download(h.controller.backups.single), isNull);
      expect(h.controller.error,
          "This file isn't the backup you chose. Nothing was restored.");
      expect(h.work.listSync(), isEmpty);
    });

    test('an older backup of this account under the latest id is refused',
        () async {
      final mk = await ready();
      await serve(mk, id: idB, backupInFile: idA);
      await h.controller.refresh();
      expect(await h.controller.download(h.controller.backups.single), isNull);
      expect(h.controller.error,
          "This file isn't the backup you chose. Nothing was restored.");
    });

    test('a sealed newer schema: kCloudNewerBackup, the plain file deleted',
        () async {
      final mk = await ready();
      // The listing says nothing (or an old version); the file says 99.
      await serve(mk, id: idA, sealedSchema: 99, listedSchema: 16);
      await h.controller.refresh();
      final before = h.server.count;
      expect(await h.controller.download(h.controller.backups.single), isNull);
      expect(h.controller.error, kCloudNewerBackup);
      expect(h.server.count, greaterThan(before), reason: 'it was fetched');
      expect(h.work.listSync(), isEmpty, reason: 'plain zip deleted');
    });

    test('a listing with a newer schema is refused with no download', () async {
      final mk = await ready();
      await serve(mk, id: idA, listedSchema: 17);
      await h.controller.refresh();
      final before = h.server.count;
      expect(await h.controller.download(h.controller.backups.single), isNull);
      expect(h.controller.error, kCloudNewerBackup);
      expect(h.server.count, before, reason: 'not a request, not a byte');
    });

    test(
        'the sealed date outside listed - 2 h .. listed + 10 min: '
        'dateMismatch', () async {
      final mk = await ready();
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
      for (final (id, sealed, _) in cases) {
        await serve(mk, id: id, sealedAt: sealed, listedAt: listed);
      }
      await h.controller.refresh();
      for (final (id, sealed, mismatch) in cases) {
        final got = await h.controller
            .download(h.controller.backups.firstWhere((b) => b.id == id));
        expect(got!.dateMismatch, mismatch, reason: '$sealed');
        expect(got.meta.createdAt, sealed);
        expect(got.meta.deviceName, 'Back office');
        await h.controller.discard(got.zip);
      }
    });

    test(
        'an older backup re-listed under its own id with a fresh date: '
        'dateMismatch', () async {
      final mk = await ready();
      // The ids match and the backup is genuine, but it was made 20 hours
      // before the date the server now lists for it.
      final listed = DateTime.now().toUtc();
      final sealed = listed.subtract(const Duration(hours: 20));
      await serve(mk, id: idA, sealedAt: sealed, listedAt: listed);
      await h.controller.refresh();
      expect(h.controller.missingNewerBackups, isFalse,
          reason: 'no local history: only the date can show it');
      final got = await h.controller.download(h.controller.backups.single);
      expect(got!.dateMismatch, isTrue);
      expect(got.meta.createdAt, sealed);
      await h.controller.discard(got.zip);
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

    test('backup ids are fresh for every upload', () async {
      await ready();
      await h.controller.backUpNow(firstUpload: true);
      await h.controller.backUpNow();
      final ids = [for (final b in h.server.beginBodies) b['backup_id']];
      expect(ids.toSet(), hasLength(2));
      for (final id in ids) {
        expect(BackupCrypto.uuidBytes(id as String), isNotNull);
      }
    });

    test(
        'the missing-backups hint: this device backed up after the newest '
        'listed backup', () async {
      final status = CloudStatusCache(await openTempSettingsBox());
      final mk = await ready(status: status);
      // Nothing backed up here yet: no hint.
      expect(h.controller.missingNewerBackups, isFalse);
      await h.controller.backUpNow(firstUpload: true);
      expect(h.controller.missingNewerBackups, isFalse,
          reason: 'the listed backup is newer than its snapshot start');
      // The server drops this device's newest and lists only an old one.
      h.server.backups.clear();
      await serve(mk, id: idA);
      await h.controller.refresh();
      expect(h.controller.missingNewerBackups, isTrue);
      expect(kCloudMissingBackups,
          'Newer backups from this device are missing from the list.');
      // Hiding them all shows it too.
      h.server.backups.clear();
      await h.controller.refresh();
      expect(h.controller.missingNewerBackups, isTrue);
      // A clock a few minutes ahead of the server's does not.
      await status.backedUp(DateTime.utc(2026, 11, 20, 10, 5));
      await serve(mk, id: idB);
      await h.controller.refresh();
      expect(h.controller.missingNewerBackups, isFalse);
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
      h = Harness()..owned = false;
      await h.signedInWithKey(randomBytes(32));
      await h.controller.start();
      expect(h.store.items, isEmpty);
      expect(h.controller.stage, CloudStage.signedOut);
      expect(h.server.count, 0);
    });
  });

  group('entitlement states (my_access)', () {
    test('none, no key: subscribe', () async {
      h = Harness(access: 'none')..signedIn();
      await h.controller.start();
      expect(h.controller.stage, CloudStage.subscribe);
    });

    test('none with a key: subscribe (nothing can be restored)', () async {
      h = Harness(access: 'none')..signedIn();
      await h.envelopeOnServer();
      await h.controller.start();
      expect(h.controller.stage, CloudStage.subscribe);
    });

    test('upload, no key yet: set a passphrase', () async {
      h = Harness()..signedIn();
      await h.controller.start();
      expect(h.controller.stage, CloudStage.setPassphrase);
    });

    test('read (lapsed), no key: subscribe', () async {
      h = Harness(access: 'read')..signedIn();
      await h.controller.start();
      expect(h.controller.stage, CloudStage.subscribe);
    });

    test('upload with a key, not unlocked here: locked', () async {
      h = Harness()..signedIn();
      await h.envelopeOnServer();
      await h.controller.start();
      expect(h.controller.stage, CloudStage.locked);
    });

    test('lapsed (read): ready, restore only; Back up now does nothing',
        () async {
      h = Harness(access: 'read');
      final k = await h.envelopeOnServer();
      await h.signedInWithKey(k.masterKey);
      await h.controller.start();
      expect(h.controller.stage, CloudStage.ready);
      expect(h.controller.access.canUpload, isFalse);
      expect(h.controller.access.canRestore, isTrue);
      final before = h.server.count;
      await h.controller.backUpNow();
      expect(h.server.count, before, reason: 'no upload attempt');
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

  test(
      'whole flow: Sign in with Apple, subscribe, passphrase, back up, '
      'list, restore (bytes identical), sign out erases', () async {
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
    expect(h.billing.bought.single, (CloudConfig.monthlyProductId, kFakeUserId),
        reason: 'appAccountToken = the user id');
    expect(h.server.verifyPurchases, 1);
    expect(h.controller.stage, CloudStage.setPassphrase);

    final keys = await h.controller.createKeys('a good passphrase');
    expect(keys.recoveryWords, hasLength(24));
    expect(h.server.envelope, isNull, reason: 'nothing leaves before commit');
    await h.controller.commitKeys(keys);
    expect(h.controller.stage, CloudStage.ready);
    final sent = jsonEncode(h.server.envelope);
    expect(sent.contains('a good passphrase'), isFalse);
    for (final w in keys.recoveryWords) {
      expect(sent.contains(' $w '), isFalse);
    }
    expect(h.store.items[CloudSecrets.masterKey], isNotNull);

    await h.controller.backUpNow();
    expect(h.controller.error, isNull);
    expect(h.controller.backups, hasLength(1));
    final stored = h.server.objects.values.single;
    expect(String.fromCharCodes(stored.sublist(0, 4)), 'OPCB');
    expect(stored.length, greaterThan(h.zip.length));
    expect(h.work.listSync(), isEmpty,
        reason: 'no plain or encrypted leftovers');

    // The file is bound to this account and this backup id (format v2),
    // which the app chose and the server used.
    final b = h.controller.backups.single;
    final begin = h.server.beginBodies.single;
    expect(begin['backup_id'], b.id);
    expect(begin['schema_version'], 16);
    expect(stored[4], 2, reason: 'format v2');
    expect(stored.sublist(41, 57), BackupCrypto.uuidBytes(b.id));
    expect(stored.sublist(25, 41), BackupCrypto.uuidBytes(kFakeUserId));
    expect(b.schemaVersion, 16, reason: 'listed');

    final got = await h.controller.download(b);
    expect(got!.zip.readAsBytesSync(), h.zip);
    expect(got.dateMismatch, isFalse);
    expect(got.meta.schemaVersion, 16);
    expect(got.meta.deviceId, h.controller.deviceId);
    await h.controller.discard(got.zip);
    expect(h.work.listSync(), isEmpty);

    await h.controller.signOut();
    expect(h.store.items, isEmpty);
    expect(h.controller.stage, CloudStage.signedOut);
    expect(h.server.paths.last, 'POST /auth/v1/logout');
  });

  test('a new device: unlock with the passphrase or the recovery words',
      () async {
    h = Harness()..signedIn();
    final k = await h.envelopeOnServer();
    await h.controller.start();
    expect(h.controller.stage, CloudStage.locked);
    await expectLater(h.controller.unlockWithPassphrase('wrong passphrase'),
        throwsA(isA<WrongSecretException>()));
    expect(h.store.items[CloudSecrets.masterKey], isNull);
    await h.controller.unlockWithRecovery(k.recoveryWords);
    expect(h.controller.stage, CloudStage.ready);
    expect(cachedKeyOf(h.store.items[CloudSecrets.masterKey]), k.masterKey);
  });

  test('Restore purchases sends the transaction to verify-purchase', () async {
    h = Harness(access: 'none')..signedIn();
    await h.controller.start();
    await h.controller.restorePurchases();
    await settle();
    await settle();
    expect(h.server.verifyPurchases, 1);
    expect(h.controller.stage, CloudStage.setPassphrase);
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
        'the same Apple ID on a new device: same account, and a key cached '
        'for it is kept; another Apple ID drops it', () async {
      h = Harness();
      final k = await h.envelopeOnServer();
      await h.controller.start();
      // This device has the key from an earlier sign-in to this account.
      h.store.items[CloudSecrets.masterKey] =
          await cachedKeyEntry(k.masterKey, userId: kFakeUserId);
      await h.controller.signInWithApple();
      expect(h.api.userId, kFakeUserId);
      expect(h.controller.stage, CloudStage.ready, reason: 'key kept');

      await h.controller.signOut();
      h.store.items[CloudSecrets.masterKey] =
          await cachedKeyEntry(k.masterKey, userId: kFakeUserId);
      h.apple.sub = '000777.another.0001';
      await h.controller.signInWithApple();
      expect(h.api.userId, isNot(kFakeUserId));
      expect(h.store.items[CloudSecrets.masterKey], isNull,
          reason: "another account's key never stays");
    });
  });

  group('delete account', () {
    Future<void> ready() async {
      h = Harness();
      final k = await h.envelopeOnServer();
      await h.signedInWithKey(k.masterKey);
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
      expect(h.store.items, before, reason: 'session and key intact');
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
      await h.envelopeOnServer();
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
      h = Harness();
      final k = await h.envelopeOnServer();
      await h.signedInWithKey(k.masterKey);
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
      expect(h.store.items, store, reason: 'session and key as they were');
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
        'session and key intact', () async {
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
    h = Harness();
    await h.signedInWithKey(randomBytes(32));
    File('${h.work.path}/pending.opcb').writeAsBytesSync([1]);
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
      expect(h.controller.stage, CloudStage.setPassphrase);
    });
  });
}
