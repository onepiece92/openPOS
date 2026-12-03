import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:drift/drift.dart' show TableUpdate;
import 'package:flutter/foundation.dart' show LicenseRegistry;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:http/http.dart' as http;

import 'package:pos_app/core/build_flags.dart';
import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/features/cloud_backup/cloud_backup_entry.dart';
import 'package:pos_app/features/cloud_backup/crypto/backup_crypto.dart';
import 'package:pos_app/features/cloud_backup/crypto/common_passwords_license.dart';
import 'package:pos_app/features/cloud_backup/crypto/envelope.dart';
import 'package:pos_app/features/cloud_backup/data/supabase_lite.dart';
import 'package:pos_app/features/cloud_backup/crypto/errors.dart';
import 'package:pos_app/features/cloud_backup/crypto/kdf.dart';
import 'package:pos_app/features/cloud_backup/crypto/passphrase_strength.dart';
import 'package:pos_app/features/cloud_backup/data/background_tasks.dart';
import 'package:pos_app/features/cloud_backup/data/secure_store.dart';
import 'package:pos_app/features/cloud_backup/presentation/cloud_backup_section.dart';
import 'package:pos_app/features/cloud_backup/presentation/cloud_nav_item.dart';
import 'package:pos_app/features/cloud_backup/presentation/key_setup_page.dart';
import 'package:pos_app/features/cloud_backup/data/models.dart';
import 'package:pos_app/core/providers/database_provider.dart';
import 'package:pos_app/features/cloud_backup/state/auto_backup.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_controller.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_device.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_providers.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_restore_keys.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_status.dart';

import '../../_support/temp_hive.dart';
import '../../_support/test_db.dart';
import '../../app_root_retry_test.dart' show pumpUntil;
import 'cloud_controller_test.dart' show Harness;
import 'fake_supabase.dart';

/// The fixes from the security and general reviews of Cloud backup.
void main() {
  late Harness h;
  var made = false;
  Harness harness({
    String access = 'upload',
    CloudStatusCache? status,
    CloudDevice? device,
    Future<File> Function(Directory)? makeSnapshot,
    Future<File> Function(Directory)? makeSnapshotNoPhotos,
    int maxBackupBytes = kCloudMaxBackupBytes,
  }) {
    made = true;
    return h = Harness(
        access: access,
        status: status,
        device: device,
        makeSnapshot: makeSnapshot,
        makeSnapshotNoPhotos: makeSnapshotNoPhotos,
        maxBackupBytes: maxBackupBytes);
  }

  tearDown(() {
    if (made) h.dispose();
    made = false;
  });

  Future<NewKeys> keysOnServer(Harness h) async {
    final k = await const KeyManager(newParams: KdfParams.testing)
        .createKeys('a good passphrase');
    h.server.envelope = {'user_id': kFakeUserId, ...k.envelope.toJson()};
    return k;
  }

  /// A backup row from another device, as list-backups shows it.
  Map<String, dynamic> otherDeviceBackup(String id, {int? schema}) => {
        'id': id,
        'object_path': '$kFakeUserId/$id.opcb',
        'size_bytes': 1000,
        'kind': 'manual',
        'device_id': '99999999-9999-4999-8999-999999999999',
        'device_name': 'Old iPad',
        'created_at': '2026-11-20T10:00:00Z',
        if (schema != null) 'schema_version': schema,
      };

  group('H1: a cached key is only ever used for its own account', () {
    test('a key cached for another user is dropped at start', () async {
      harness();
      final k = await keysOnServer(h);
      await h.signedInWithKey(k.masterKey, userId: 'another-user');
      await h.controller.start();
      expect(h.controller.stage, CloudStage.locked);
      expect(h.store.items[CloudSecrets.masterKey], isNull);
    });

    test('a key whose check value is not the envelope\'s is dropped', () async {
      harness();
      await keysOnServer(h);
      // A key for this user id, but not this account's envelope (an old
      // account under a reused id, or a swapped envelope).
      await h.signedInWithKey(randomBytes(32));
      await h.controller.start();
      expect(h.controller.stage, CloudStage.locked);
      expect(h.store.items[CloudSecrets.masterKey], isNull);
    });

    test('an old-format (plain) cached key is never used', () async {
      harness();
      final k = await keysOnServer(h);
      h.signedIn();
      h.store.items[CloudSecrets.masterKey] = base64.encode(k.masterKey);
      await h.controller.start();
      expect(h.controller.stage, CloudStage.locked);
    });

    test('the cached entry is {user_id, mk, key_check}', () async {
      harness();
      final k = await keysOnServer(h);
      h.signedIn();
      await h.controller.start();
      await h.controller.unlockWithPassphrase('a good passphrase');
      final entry = jsonDecode(h.store.items[CloudSecrets.masterKey]!) as Map;
      expect(entry['user_id'], kFakeUserId);
      expect(base64.decode(entry['mk'] as String), k.masterKey);
      expect(entry['key_check'], k.envelope.keyCheck);
      expect(await keyCheckOf(k.masterKey), hasLength(32));
    });

    test('a revoked session erases the cached key', () async {
      harness();
      final k = await keysOnServer(h);
      await h.signedInWithKey(k.masterKey);
      // The saved access token has expired and the refresh token is gone.
      final s = jsonDecode(h.store.items[CloudSecrets.session]!) as Map;
      h.store.items[CloudSecrets.session] = jsonEncode({
        ...s,
        'expires_at': DateTime.now()
            .toUtc()
            .subtract(const Duration(hours: 1))
            .toIso8601String(),
        'refresh_token': 'revoked',
      });
      await h.controller.start();
      expect(h.controller.stage, CloudStage.signedOut);
      expect(h.store.items[CloudSecrets.masterKey], isNull);
      expect(h.store.items[CloudSecrets.session], isNull);
    });

    test('signing in as a different user drops the other user\'s key',
        () async {
      harness();
      final k = await keysOnServer(h);
      h.store.items[CloudSecrets.masterKey] =
          await cachedKeyEntry(k.masterKey, userId: 'previous-user');
      await h.controller.start(); // signed out, key dropped with no session
      expect(h.store.items[CloudSecrets.masterKey], isNull);
      h.store.items[CloudSecrets.masterKey] =
          await cachedKeyEntry(k.masterKey, userId: 'previous-user');
      await h.controller.signInWithApple();
      expect(h.controller.stage, CloudStage.locked);
      expect(h.store.items[CloudSecrets.masterKey], isNull);
    });
  });

  group('H2: one envelope per account', () {
    test('another device set it up first: refetch, locked, plain message',
        () async {
      harness();
      h.signedIn();
      await h.controller.start();
      expect(h.controller.stage, CloudStage.setPassphrase);
      final mine = await h.controller.createKeys('a good passphrase');
      // Meanwhile on the other device:
      final theirs = await keysOnServer(h);
      await h.controller.commitKeys(mine);
      expect(h.controller.stage, CloudStage.locked);
      expect(h.controller.error, kCloudAlreadySetUp);
      expect(h.controller.isUnlocked, isFalse);
      expect(h.store.items[CloudSecrets.masterKey], isNull);
      expect(h.server.envelope!['key_check'], theirs.envelope.keyCheck,
          reason: 'theirs stays; nothing was overwritten');
      final post = h.server.requests.lastWhere(
          (r) => r.method == 'POST' && r.url.path == '/rest/v1/key_envelopes');
      expect(post.headers['Prefer'], isNot(contains('merge-duplicates')));
      expect((jsonDecode((post as http.Request).body) as Map)['key_check'],
          mine.envelope.keyCheck);
      // Their passphrase unlocks it.
      await h.controller.unlockWithPassphrase('a good passphrase');
      expect(h.controller.stage, CloudStage.ready);
    });
  });

  group('#1: an empty device never uploads over existing backups', () {
    late Box<dynamic> settings;
    setUp(() async => settings = await openTempSettingsBox());

    test('manual: refused until the user chooses to back up anyway', () async {
      harness(status: CloudStatusCache(settings));
      final k = await keysOnServer(h);
      await h.signedInWithKey(k.masterKey);
      h.server.backups
          .add(otherDeviceBackup('b0000001-0000-0000-0000-000000000000'));
      await h.controller.start();
      expect(h.controller.needsRestoreChoice, isTrue);
      expect(await h.controller.backUpNow(), isFalse);
      expect(h.controller.error, kCloudRestoreFirstBody);
      expect(h.server.uploadKinds, isEmpty);
      expect(await h.controller.backUpNow(firstUpload: true), isTrue);
      expect(h.controller.needsRestoreChoice, isFalse);
      expect(CloudStatusCache(settings).deviceHasHistory, isTrue);
      expect(await h.controller.backUpNow(), isTrue, reason: 'from now on');
    });

    test('a restored cloud backup counts as this device\'s history', () async {
      await CloudStatusCache(settings).markDeviceHistory();
      harness(status: CloudStatusCache(settings));
      h.server.backups
          .add(otherDeviceBackup('b0000001-0000-0000-0000-000000000000'));
      expect(h.controller.needsRestoreChoice, isFalse);
    });

    test('automatic: holds back, remembers why, then never asks the server',
        () async {
      final status = CloudStatusCache(settings);
      await status.setAccess('upload');
      var runs = 0;
      final auto = AutoCloudBackup(
        isOn: () => true,
        status: status,
        schedule: AutoBackupSchedule(settings),
        isUploading: () => false,
        keyOnDevice: () async => true,
        run: () async {
          runs++;
          await status.setRestoreFirst(true); // what the run found
          return CloudRunOutcome.notReady;
        },
        background: MemoryBackgroundScheduler(),
      );
      expect(await auto.trigger(AutoBackupTrigger.appOpen),
          AutoBackupResult.ineligible);
      await AutoBackupSchedule(settings).succeeded(); // no back-off
      expect(await auto.trigger(AutoBackupTrigger.closeDay),
          AutoBackupResult.ineligible);
      expect(runs, 1, reason: 'the flag stops it locally');
    });

    test('automatic: a shop with no orders and no products is never sent',
        () async {
      final status = CloudStatusCache(settings);
      await status.setAccess('upload');
      var runs = 0;
      final auto = AutoCloudBackup(
        isOn: () => true,
        status: status,
        schedule: AutoBackupSchedule(settings),
        isUploading: () => false,
        keyOnDevice: () async => true,
        shopIsEmpty: () async => true,
        run: () async {
          runs++;
          return CloudRunOutcome.backedUp;
        },
        background: MemoryBackgroundScheduler(),
      );
      expect(await auto.trigger(AutoBackupTrigger.appOpen),
          AutoBackupResult.ineligible);
      expect(runs, 0);
    });

    testWidgets(
        'the screen asks "Restore your shop first?"; "anyway" confirms, '
        'then backs up', (tester) async {
      final server = FakeSupabase();
      final store = MemorySecureStore();
      final work = Directory.systemTemp.createTempSync('cloud_first');
      addTearDown(() => work.deleteSync(recursive: true));
      debugCloudBuildOverride = true;
      debugCloudPlatform = 'ios';
      addTearDown(() {
        debugCloudBuildOverride = null;
        debugCloudPlatform = null;
      });
      await tester.runAsync(() async {
        final k = await const KeyManager(newParams: KdfParams.testing)
            .createKeys('a good passphrase');
        server.envelope = {'user_id': kFakeUserId, ...k.envelope.toJson()};
        store.items[CloudSecrets.session] = jsonEncode(server.serverSession());
        store.items[CloudSecrets.masterKey] = await cachedKeyEntry(k.masterKey);
      });
      await settings.put('cloud_backup_keychain_owned', true);
      server.backups
          .add(otherDeviceBackup('b0000001-0000-0000-0000-000000000000'));
      final restored = <File>[];
      await tester.pumpWidget(ProviderScope(
        overrides: [
          settingsBoxProvider.overrideWithValue(settings),
          cloudConfigProvider.overrideWithValue(kFakeConfig),
          cloudHttpClientProvider.overrideWith((_) => server.client),
          cloudSecureStoreProvider.overrideWithValue(store),
          cloudWorkDirProvider.overrideWithValue(() async => work),
          cloudBillingFactoryProvider.overrideWithValue(FakeBilling.new),
          cloudKeyManagerProvider.overrideWithValue(
              const KeyManager(newParams: KdfParams.testing)),
          cloudSnapshotProvider.overrideWithValue((dir) async =>
              File('${dir.path}/snap.zip')..writeAsBytesSync(Uint8List(5000))),
        ],
        child: MaterialApp(
            home: Scaffold(
                body: SingleChildScrollView(
                    child: CloudBackupSection(
                        restoreZip: (z, {origin, warning = false}) async =>
                            restored.add(z))))),
      ));
      await pumpUntil(
          tester,
          () => find
              .byKey(const ValueKey('cloud-restore-first'))
              .evaluate()
              .isNotEmpty);
      expect(find.text(kCloudRestoreFirstTitle), findsOneWidget);
      expect(find.byKey(const ValueKey('cloud-back-up-now')), findsNothing);
      expect(find.text('Old iPad'), findsOneWidget,
          reason: 'grouped by device');

      // Restore latest: the confirm says it is from another device.
      await tester.tap(find.byKey(const ValueKey('cloud-restore-latest')));
      await tester.pumpAndSettle();
      final text = tester
          .widget<Text>(
              find.byKey(const ValueKey('cloud-restore-confirm-text')))
          .data!;
      expect(text, contains('Old iPad'));
      expect(text, contains('from another device'));
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('cloud-back-up-anyway')));
      await tester.pumpAndSettle();
      expect(find.text(kCloudBackUpAnywayConfirm), findsOneWidget);
      expect(server.uploadKinds, isEmpty, reason: 'nothing before confirm');
      await tester
          .tap(find.byKey(const ValueKey('cloud-back-up-anyway-confirm')));
      await pumpUntil(tester, () => server.backups.length == 2);
      await pumpUntil(
          tester,
          () => find
              .byKey(const ValueKey('cloud-back-up-now'))
              .evaluate()
              .isNotEmpty);
      expect(find.textContaining('(This device)'), findsOneWidget);
      expect(CloudStatusCache(settings).deviceHasHistory, isTrue);
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('#3: devices', () {
    late Box<dynamic> settings;
    setUp(() async => settings = await openTempSettingsBox());

    test('one id per install, sent with a name on every upload', () async {
      final device = CloudDevice(settings, defaultName: () => 'iPad');
      harness(status: CloudStatusCache(settings), device: device);
      final k = await keysOnServer(h);
      await h.signedInWithKey(k.masterKey);
      await h.controller.start();
      await h.controller.backUpNow();
      await h.controller.renameDevice('  Front counter  ');
      await h.controller.backUpNow();
      final bodies = h.server.beginBodies;
      expect(bodies, hasLength(2));
      expect(bodies[0]['device_id'], device.id);
      expect(bodies[1]['device_id'], device.id, reason: 'stable');
      expect(bodies[0]['device_name'], 'iPad', reason: 'from the idiom');
      expect(bodies[1]['device_name'], 'Front counter');
      expect(h.controller.backups.first.deviceId, device.id);
      expect(h.controller.backups.first.deviceName, 'Front counter');
    });

    test('names are trimmed to 60 characters; empty goes back to default',
        () async {
      final d = CloudDevice(settings, defaultName: () => 'iPhone');
      await d.setName('x' * 80);
      expect(d.name, hasLength(kCloudDeviceNameMax));
      await d.setName('   ');
      expect(d.name, 'iPhone');
    });

    test('the list groups by device, this device first', () {
      const mine = '11111111-1111-4111-8111-111111111111';
      final all = [
        for (final (id, dev, name, day) in [
          ('a', '22222222-2222-4222-8222-222222222222', 'Old iPad', 25),
          ('b', mine, 'Counter', 20),
          ('c', '22222222-2222-4222-8222-222222222222', 'Old iPad', 24),
        ])
          RemoteBackup(
              id: id,
              objectPath: '$kFakeUserId/$id.opcb',
              sizeBytes: 1,
              kind: 'manual',
              createdAt: DateTime(2026, 11, day),
              deviceId: dev,
              deviceName: name),
      ];
      final groups = groupBackupsByDevice(all, mine);
      expect(groups.map((g) => g.name), ['Counter', 'Old iPad']);
      expect(groups.first.thisDevice, isTrue);
      expect(groups.last.backups.map((b) => b.id), ['a', 'c']);
    });
  });

  group('#4/#9/#10: abort, stop', () {
    test('a failed upload aborts its server session', () async {
      harness();
      final k = await keysOnServer(h);
      await h.signedInWithKey(k.masterKey);
      await h.controller.start();
      h.server.failTusCreate = true;
      expect(await h.controller.backUpNow(), isFalse);
      expect(h.server.aborted, hasLength(1));
      expect(h.server.pendingCount, 0);
      // The next one is not blocked by a stuck "upload in progress".
      expect(await h.controller.backUpNow(), isTrue);
    });

    test('a stopped upload aborts its session and stores nothing', () async {
      harness();
      final k = await keysOnServer(h);
      await h.signedInWithKey(k.masterKey);
      await h.controller.start();
      h.server.onTusCreate = h.uploadState.requestCancel;
      expect(await h.controller.backUpNow(), isFalse);
      expect(h.controller.error, kCloudStopped);
      expect(h.server.aborted, hasLength(1));
      expect(h.server.backups, isEmpty);
      expect(h.uploadState.running, isFalse);
    });

    test('cancelAndWait stops a running upload and waits for its end',
        () async {
      final gate = Completer<void>();
      harness(makeSnapshot: (dir) async {
        await gate.future;
        return File('${dir.path}/snap.zip')..writeAsBytesSync([1, 2, 3]);
      });
      final k = await keysOnServer(h);
      await h.signedInWithKey(k.masterKey);
      await h.controller.start();
      final run = h.controller.backUpNow();
      expect(h.uploadState.running, isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 5));
      expect(h.uploadState.localStep, isTrue, reason: 'in the snapshot');
      // A short give-up time does not apply to a local step: a restore
      // never swaps files under a running snapshot.
      final stop = h.uploadState
          .cancelAndWait(timeout: const Duration(milliseconds: 20));
      var stopped = false;
      unawaited(stop.then((_) => stopped = true));
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(stopped, isFalse, reason: 'waits for the snapshot to end');
      gate.complete();
      expect(await run, isFalse);
      await stop;
      expect(h.server.uploadKinds, isEmpty, reason: 'stopped before begin');
      expect(h.uploadState.localStep, isFalse);
    });

    test(
        'cancelAndWait gives up after the timeout once only the network '
        'is left', () async {
      final s = CloudUploadState()..tryBegin();
      final t = Stopwatch()..start();
      await s.cancelAndWait(timeout: const Duration(milliseconds: 30));
      expect(t.elapsedMilliseconds, lessThan(1000));
      expect(s.cancelRequested, isTrue);
    });

    test('encrypting stops between chunks when asked', () async {
      final dir = Directory.systemTemp.createTempSync('cloud_enc_stop');
      addTearDown(() => dir.deleteSync(recursive: true));
      final src = File('${dir.path}/z.zip')
        ..writeAsBytesSync(List.filled(64 * 1024 * 8, 1));
      var chunks = 0;
      await expectLater(
          const BackupCrypto().encryptFile(
              src: src,
              dest: File('${dir.path}/z.opcb'),
              masterKey: randomBytes(32),
              userId: kFakeUserId,
              backupId: '6f1c2a9e-1111-4c2d-9b7a-0123456789ab',
              schemaVersion: 16,
              cancelled: () => ++chunks > 2),
          throwsA(isA<CancelledException>()));
      expect(chunks, 3);
    });
  });

  group('#5: size and quota', () {
    late Box<dynamic> settings;
    setUp(() async => settings = await openTempSettingsBox());

    Future<File> small(Directory dir) async =>
        File('${dir.path}/small.zip')..writeAsBytesSync(List.filled(500, 7));

    test('manual over the limit: nothing sent, then without photos', () async {
      harness(makeSnapshotNoPhotos: small, maxBackupBytes: 100000);
      final k = await keysOnServer(h);
      await h.signedInWithKey(k.masterKey);
      await h.controller.start();
      expect(await h.controller.backUpNow(), isFalse);
      expect(h.controller.tooLarge, isTrue);
      expect(h.controller.error, kCloudTooLarge);
      expect(h.server.beginBodies, isEmpty, reason: 'checked before');
      expect(await h.controller.backUpNow(includePhotos: false), isTrue);
    });

    test('automatic over the limit: without photos, with a note', () async {
      final status = CloudStatusCache(settings);
      harness(
          status: status, makeSnapshotNoPhotos: small, maxBackupBytes: 100000);
      final k = await keysOnServer(h);
      await h.signedInWithKey(k.masterKey);
      await h.controller.start();
      expect(await h.controller.backUpNow(kind: 'auto'), isTrue);
      expect(status.lastNote, kCloudNoPhotosNote);
      expect(h.server.uploadKinds, ['auto']);
      await status.backedUp(DateTime.now());
      expect(status.lastNote, isNull, reason: 'a full backup clears it');
    });

    test('over quota: used and limit shown, delete frees space', () async {
      harness();
      final k = await keysOnServer(h);
      await h.signedInWithKey(k.masterKey);
      await h.controller.start();
      await h.controller.backUpNow(); // one backup
      h.server.quotaBytes = h.server.usageBytes + 10;
      expect(await h.controller.backUpNow(), isFalse);
      expect(h.controller.quotaFull, isTrue);
      expect(h.controller.usedBytes, h.server.usageBytes);
      expect(h.controller.quotaBytes, h.server.quotaBytes);
      expect(
          cloudQuotaLine(1932735283, 2147483648),
          'Your cloud space is full: 1.8 GB of 2.0 GB used. '
          'Delete old backups below.');
      // A server error: nothing deleted, "try again", and a retry works.
      h.server.failNextDelete = true;
      await h.controller.deleteBackup(h.controller.backups.single);
      expect(h.controller.error, kCloudDeleteFailed);
      expect(h.server.backups, hasLength(1));
      await h.controller.deleteBackup(h.controller.backups.single);
      expect(h.controller.error, isNull);
      expect(h.server.backups, isEmpty);
      expect(h.controller.backups, isEmpty);
      expect(h.controller.quotaFull, isFalse);
      expect(await h.controller.backUpNow(), isTrue);
    });

    test('a backup from a newer app is refused before downloading', () async {
      harness();
      final k = await keysOnServer(h);
      await h.signedInWithKey(k.masterKey);
      h.server.backups.add(otherDeviceBackup(
          'b0000009-0000-0000-0000-000000000000',
          schema: 99));
      await h.controller.start();
      final before = h.server.count;
      expect(await h.controller.download(h.controller.backups.single), isNull);
      expect(h.controller.error, kCloudNewerBackup);
      expect(h.server.count, before, reason: 'not a byte fetched');
    });
  });

  group('#7: what "backed up" means', () {
    late Box<dynamic> settings;
    setUp(() async => settings = await openTempSettingsBox());

    test('lastBackupAt is when the snapshot STARTED', () async {
      final status = CloudStatusCache(settings);
      late DateTime snapAt;
      harness(
          status: status,
          makeSnapshot: (dir) async {
            snapAt = DateTime.now();
            await Future<void>.delayed(const Duration(milliseconds: 50));
            return File('${dir.path}/snap.zip')..writeAsBytesSync([1, 2, 3]);
          });
      final k = await keysOnServer(h);
      await h.signedInWithKey(k.masterKey);
      await h.controller.start();
      await h.controller.backUpNow();
      expect(status.lastBackupAt!.isAfter(snapAt), isFalse);
    });

    test(
        'customers, expenses, day closes and settings count as changes; '
        'bookkeeping does not', () async {
      final db = openInMemoryDatabase();
      addTearDown(db.close);
      final c = ProviderContainer(overrides: [
        settingsBoxProvider.overrideWithValue(settings),
        databaseProvider.overrideWithValue(db),
      ]);
      addTearDown(c.dispose);
      DateTime? last;
      final sub = c.listen(cloudLastChangeProvider, (_, v) {
        if (v.hasValue) last = v.value;
      }, fireImmediately: true);
      addTearDown(sub.close);
      Future<void> tick() =>
          Future<void>.delayed(const Duration(milliseconds: 30));
      await tick();
      expect(last, isNull, reason: 'an empty shop');
      await settings.put('cloud_backup_last_at', 'x'); // bookkeeping
      await settings.put('review_last_prompt_at', 'x');
      await tick();
      expect(last, isNull);
      await db.customStatement(
          "INSERT INTO customers (name, created_at, updated_at) VALUES "
          "('Ann', 1700000000, 1700000000)");
      db.notifyUpdates({TableUpdate.onTable(db.customers)});
      await tick();
      expect(last, DateTime.fromMillisecondsSinceEpoch(1700000000 * 1000));
      await settings.put('store_name', 'Tea House');
      await tick();
      expect(last!.year, DateTime.now().year, reason: 'a settings change now');
      expect(settings.get(kCloudSettingsChangedAtKey), isNotNull);
    });
  });

  group('#6: a restore keeps this device\'s cloud keys', () {
    late Box<dynamic> settings;
    setUp(() async => settings = await openTempSettingsBox());

    test('device id, name, status, owned flag and the switch come back',
        () async {
      await settings.putAll({
        kFeaturesKey: {Feature.cloudBackup.name: true, 'tips': true},
        'cloud_backup_keychain_owned': true,
        kCloudDeviceIdKey: '11111111-1111-4111-8111-111111111111',
        kCloudDeviceNameKey: 'Counter',
        kCloudAccessCacheKey: 'upload',
        kCloudLastVerifyKey: '2026-11-28T00:00:00Z',
        kCloudAutoFailuresKey: 2,
      });
      final before = cloudKeysBeforeRestore(settings);
      // The restore swaps in the other device's settings.
      await settings.clear();
      await settings.putAll({
        kFeaturesKey: {Feature.cloudBackup.name: false, 'tips': false},
        kCloudDeviceIdKey: '22222222-2222-4222-8222-222222222222',
        kCloudDeviceNameKey: 'Old iPad',
        kCloudLastBackupAtKey: '2026-01-01T00:00:00Z',
        kCloudDeviceHistoryKey: true,
      });
      expect(await cloudKeysAfterRestore(settings, before), isTrue);
      expect(settings.get(kCloudDeviceIdKey),
          '11111111-1111-4111-8111-111111111111');
      expect(settings.get(kCloudDeviceNameKey), 'Counter');
      expect(settings.get('cloud_backup_keychain_owned'), isTrue);
      expect(settings.get(kCloudAccessCacheKey), 'upload');
      expect(settings.get(kCloudLastVerifyKey), '2026-11-28T00:00:00Z');
      expect(settings.get(kCloudAutoFailuresKey), 2);
      expect(settings.get(kCloudLastBackupAtKey), isNull,
          reason: 'absent here before: the backup\'s goes');
      expect(settings.get(kCloudDeviceHistoryKey), isNull);
      final f = settings.get(kFeaturesKey) as Map;
      expect(f[Feature.cloudBackup.name], isTrue);
      expect(f['tips'], isFalse, reason: 'other switches are the backup\'s');
    });

    test('a cloud restore marks history only once it is really in place',
        () async {
      cloudRestoreFromCloud = true;
      addTearDown(() => cloudRestoreFromCloud = false);
      await settings.put(kCloudRestoreFirstKey, true);
      final before = cloudKeysBeforeRestore(settings);
      expect(settings.get(kCloudDeviceHistoryKey), isNull,
          reason: 'nothing written before the swap');
      // Rolled back (or rejected): no history.
      await cloudKeysAfterRestore(settings, before);
      expect(settings.get(kCloudDeviceHistoryKey), isNull);
      expect(settings.get(kCloudRestoreFirstKey), isTrue);
      // Restored.
      await cloudKeysAfterRestore(settings, before, restored: true);
      expect(settings.get(kCloudDeviceHistoryKey), isTrue);
      expect(settings.get(kCloudRestoreFirstKey), isNull);
    });

    test('a restore from a file never counts as cloud history', () async {
      final before = cloudKeysBeforeRestore(settings);
      await cloudKeysAfterRestore(settings, before, restored: true);
      expect(settings.get(kCloudDeviceHistoryKey), isNull);
    });

    test('switch off after the restore: the iOS request is withdrawn',
        () async {
      debugCloudBuildOverride = true;
      debugCloudPlatform = 'ios';
      final bg = MemoryBackgroundScheduler();
      debugCloudBackgroundScheduler = bg;
      addTearDown(() {
        debugCloudBuildOverride = null;
        debugCloudPlatform = null;
        debugCloudBackgroundScheduler = null;
      });
      await settings.put(kFeaturesKey, {Feature.cloudBackup.name: false});
      final before = cloudBackupKeysBeforeRestore();
      await settings.put(kFeaturesKey, {Feature.cloudBackup.name: true});
      await cloudBackupKeysAfterRestore(before);
      expect(bg.cancels, 1);
      expect((settings.get(kFeaturesKey) as Map)[Feature.cloudBackup.name],
          isFalse);
    });
  });

  group('#8: trigger order', () {
    test('close day is remembered even while an upload runs', () async {
      final settings = await openTempSettingsBox();
      final status = CloudStatusCache(settings);
      await status.setAccess('upload');
      final schedule = AutoBackupSchedule(settings);
      final auto = AutoCloudBackup(
        isOn: () => true,
        status: status,
        schedule: schedule,
        isUploading: () => true,
        keyOnDevice: () async => true,
        run: () async => CloudRunOutcome.backedUp,
        background: MemoryBackgroundScheduler(),
      );
      expect(await auto.trigger(AutoBackupTrigger.closeDay),
          AutoBackupResult.busy);
      expect(schedule.pending, isTrue);
    });
  });

  group('M1: passphrase strength', () {
    test('length, words or mixed kinds, and not common', () {
      expect(checkPassphrase('short words').ok, isFalse);
      expect(checkPassphrase('abcdefghijklmn').problem,
          'Use at least 3 words, or mix letters, numbers and symbols.');
      expect(
          checkPassphrase('iloveyou1234').problem, contains('common password'));
      expect(checkPassphrase('passwordpassword').ok, isFalse);
      expect(checkPassphrase('aaaaaaaaaaaaaaaa').ok, isFalse);
      expect(checkPassphrase('correct horse battery').ok, isTrue);
      expect(checkPassphrase('Tr0ub4dor&3xyz').ok, isTrue);
      expect(checkPassphrase('correct horse battery staple tree').strength,
          PassphraseStrength.strong);
      expect(commonPasswords.length, greaterThan(9000));
      expect(commonPasswords, contains('qwerty'));
    });

    test('Generate gives 6 BIP-39 words that pass', () {
      final p = generatePassphrase(Random(1));
      expect(p.split(' '), hasLength(6));
      expect(checkPassphrase(p).ok, isTrue);
      expect(generatePassphrase(Random(2)), isNot(p));
    });

    test('the same passphrase in any Unicode form unlocks (NFKC)', () async {
      final k = await const KeyManager(newParams: KdfParams.testing)
          .createKeys('ﬁsh and chips daily');
      final mk = await const KeyManager()
          .unlockWithPassphrase(k.envelope, 'fish and chips daily');
      expect(mk, k.masterKey);
    });

    test('recovery needs exactly 24 words', () async {
      final k = await const KeyManager(newParams: KdfParams.testing)
          .createKeys('a good passphrase');
      await expectLater(
          const KeyManager()
              .unlockWithRecovery(k.envelope, k.recoveryWords.sublist(0, 23)),
          throwsA(isA<WrongSecretException>()));
      expect(
          await const KeyManager()
              .unlockWithRecovery(k.envelope, [...k.recoveryWords, '']),
          k.masterKey);
    });

    testWidgets('the setup page shows a meter and can generate one',
        (tester) async {
      harness();
      await tester.pumpWidget(
          MaterialApp(home: KeySetupPage(controller: h.controller)));
      await tester.enterText(find.byKey(const ValueKey('key-pass')), 'abc');
      await tester.pump();
      expect(find.byKey(const ValueKey('key-meter')), findsOneWidget);
      expect(find.text('Use at least 12 characters.'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('key-generate')));
      await tester.pump();
      final pass = tester
          .widget<TextField>(find.byKey(const ValueKey('key-pass')))
          .controller!
          .text;
      expect(pass.split(' '), hasLength(6));
      expect(
          tester
              .widget<TextField>(find.byKey(const ValueKey('key-pass')))
              .enableSuggestions,
          isFalse);
    });
  });

  group('security Lows', () {
    test('an empty key_check counts as none, not a mismatch', () async {
      final k = await const KeyManager(newParams: KdfParams.testing)
          .createKeys('a good passphrase');
      final env =
          KeyEnvelope.fromJson({...k.envelope.toJson(), 'key_check': ''});
      expect(
          await const KeyManager()
              .unlockWithPassphrase(env, 'a good passphrase'),
          k.masterKey);
      harness();
      h.server.envelope = {
        'user_id': kFakeUserId,
        ...k.envelope.toJson(),
        'key_check': '',
      };
      await h.signedInWithKey(k.masterKey);
      await h.controller.start();
      expect(h.controller.stage, CloudStage.ready, reason: 'key kept');
    });

    test('a download link off the project host is refused', () async {
      harness();
      final k = await keysOnServer(h);
      await h.signedInWithKey(k.masterKey);
      await h.controller.start();
      await h.controller.backUpNow();
      h.server.downloadUrlBase = 'https://evil.example.com';
      await expectLater(
          h.api.downloadUrl(h.controller.backups.single.id),
          throwsA(isA<CloudApiException>()
              .having((e) => e.code, 'code', 'bad_download_url')));
      h.server.downloadUrlBase = '$kFakeUrl:8443';
      await expectLater(h.api.downloadUrl(h.controller.backups.single.id),
          throwsA(isA<CloudApiException>()));
      h.server.downloadUrlBase = null;
      expect((await h.api.downloadUrl(h.controller.backups.single.id)).host,
          'ref.supabase.co');
    });

    test('the SecLists notice is registered in the cloud build', () async {
      debugCloudBuildOverride = true;
      addTearDown(() => debugCloudBuildOverride = null);
      cloudBackupHost(child: const SizedBox());
      final licenses = await LicenseRegistry.licenses.toList();
      final entry =
          licenses.where((l) => l.packages.contains(kSecListsPackage)).toList();
      expect(entry, hasLength(1));
      cloudBackupHost(child: const SizedBox()); // once only
      expect(
          (await LicenseRegistry.licenses.toList())
              .where((l) => l.packages.contains(kSecListsPackage)),
          hasLength(1));
      expect(entry.single.paragraphs.map((p) => p.text).join('\n'),
          contains('Copyright (c) 2018 Daniel Miessler'));
    });
  });

  group('M3: key settings from the server are bounded', () {
    setUp(() => debugAllowTestKdfParams = false);
    tearDown(() => debugAllowTestKdfParams = true);

    test('memory 19–256 MiB, iterations 1–10, parallelism 1–4', () {
      bool ok(int m, int t, int p) =>
          KdfParams(memoryKiB: m, iterations: t, parallelism: p).withinBounds;
      expect(ok(19 * 1024, 1, 1), isTrue);
      expect(ok(256 * 1024, 10, 4), isTrue);
      expect(ok(19 * 1024 - 1, 3, 1), isFalse);
      expect(ok(256 * 1024 + 1, 3, 1), isFalse);
      expect(ok(64 * 1024, 0, 1), isFalse);
      expect(ok(64 * 1024, 11, 1), isFalse);
      expect(ok(64 * 1024, 3, 0), isFalse);
      expect(ok(64 * 1024, 3, 5), isFalse);
      expect(KdfParams.standard.withinBounds, isTrue);
      expect(KdfParams.lowMemory.withinBounds, isTrue);
    });

    test('an out-of-bounds envelope is refused before any work', () async {
      final kdf = _CountingKdf();
      final weak = KeyEnvelope(
        params: KdfParams.testing,
        salt: randomBytes(16),
        wrappedMkPass: randomBytes(72),
        wrappedMkRecovery: randomBytes(72),
      );
      await expectLater(KeyManager(kdf: kdf).unlockWithPassphrase(weak, 'x'),
          throwsA(isA<UnsupportedKdfException>()));
      expect(kdf.calls, 0);
      expect(() => KdfParams.fromJson(const {'m': '1', 't': 1, 'p': 1}),
          throwsA(isA<UnsupportedKdfException>()));
    });
  });

  group('M4: sign-out', () {
    test('refreshes an expired token first, then logs out', () async {
      harness();
      h.signedIn();
      await h.controller.start();
      final s = jsonDecode(h.store.items[CloudSecrets.session]!) as Map;
      h.store.items[CloudSecrets.session] = jsonEncode({
        ...s,
        'expires_at': DateTime.now()
            .toUtc()
            .subtract(const Duration(minutes: 5))
            .toIso8601String(),
      });
      await h.api.loadSession();
      final refreshes = h.server.refreshes;
      await h.controller.signOut();
      expect(h.server.refreshes, refreshes + 1);
      final logout = h.server.requests.last;
      expect(logout.url.path, '/auth/v1/logout');
      expect(logout.headers['Authorization'],
          'Bearer access-${h.server.tokenSerial}');
    });
  });
}

class _CountingKdf implements PassphraseKdf {
  int calls = 0;
  @override
  Future<Uint8List> derive(String p, Uint8List salt, KdfParams params) async {
    calls++;
    return Uint8List(32);
  }
}
