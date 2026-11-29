import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'package:pos_app/core/build_flags.dart';
import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/features/cloud_backup/cloud_backup_entry.dart';
import 'package:pos_app/features/cloud_backup/crypto/envelope.dart';
import 'package:pos_app/features/cloud_backup/crypto/kdf.dart';
import 'package:pos_app/features/cloud_backup/data/background_tasks.dart';
import 'package:pos_app/features/cloud_backup/data/secure_store.dart';
import 'package:pos_app/features/cloud_backup/presentation/cloud_backup_section.dart';
import 'package:pos_app/features/cloud_backup/presentation/cloud_nav_item.dart';
import 'package:pos_app/features/cloud_backup/state/auto_backup.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_controller.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_providers.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_status.dart';

import '../../_support/temp_hive.dart';
import '../../app_root_retry_test.dart' show pumpUntil;
import 'fake_supabase.dart';

/// Automatic Cloud backup: when each trigger fires (and when it must not),
/// the failure back-off, the one shared upload slot, and that Android, the
/// offline build and the switch off never schedule anything.
void main() {
  late Box<dynamic> settings;
  late CloudStatusCache status;
  late AutoBackupSchedule schedule;

  setUp(() async {
    settings = await openTempSettingsBox();
    status = CloudStatusCache(settings);
    schedule = AutoBackupSchedule(settings);
  });

  group('back-off', () {
    test('15 min, 1 h, 4 h, 12 h, then 24 h each time', () {
      expect([
        for (var i = 1; i <= 7; i++) autoBackupBackoff(i)
      ], const [
        Duration(minutes: 15),
        Duration(hours: 1),
        Duration(hours: 4),
        Duration(hours: 12),
        Duration(hours: 24),
        Duration(hours: 24),
        Duration(hours: 24),
      ]);
    });

    test('each failure waits longer; a success resets it', () async {
      final t = DateTime(2026, 11, 29, 9);
      expect(await schedule.failed(t), t.add(const Duration(minutes: 15)));
      expect(await schedule.failed(t), t.add(const Duration(hours: 1)));
      expect(await schedule.failed(t), t.add(const Duration(hours: 4)));
      expect(schedule.failures, 3);
      expect(schedule.waiting(t.add(const Duration(hours: 3))), isTrue);
      expect(schedule.waiting(t.add(const Duration(hours: 4))), isFalse);
      await schedule.succeeded();
      expect(schedule.failures, 0);
      expect(schedule.retryAt, isNull);
      expect(await schedule.failed(t), t.add(const Duration(minutes: 15)));
    });

    test('erased with the rest of the cloud status (sign-out, reset)',
        () async {
      await schedule.failed(DateTime.now());
      await schedule.markPending();
      await status.clear();
      expect(schedule.failures, 0);
      expect(schedule.pending, isFalse);
    });
  });

  group('AutoCloudBackup.trigger', () {
    late DateTime now;
    late bool on;
    late bool key;
    late bool uploading;
    late List<CloudRunOutcome> outcomes;
    late int runs;
    late MemoryBackgroundScheduler bg;
    late AutoCloudBackup auto;

    setUp(() async {
      now = DateTime(2026, 11, 29, 9);
      on = true;
      key = true;
      uploading = false;
      outcomes = [];
      runs = 0;
      bg = MemoryBackgroundScheduler();
      await status.setAccess('upload');
      auto = AutoCloudBackup(
        isOn: () => on,
        status: status,
        schedule: schedule,
        isUploading: () => uploading,
        keyOnDevice: () async => key,
        run: () async {
          runs++;
          final o = outcomes.isEmpty
              ? CloudRunOutcome.backedUp
              : outcomes.removeAt(0);
          if (o == CloudRunOutcome.backedUp) await status.backedUp(now);
          return o;
        },
        background: bg,
        now: () => now,
      );
    });

    Future<void> lastBackup(Duration ago) => status.backedUp(now.subtract(ago));

    test('open/resume: runs only when the last backup is 24 h old', () async {
      await lastBackup(const Duration(hours: 23, minutes: 59));
      expect(await auto.trigger(AutoBackupTrigger.appOpen),
          AutoBackupResult.notDue);
      expect(await auto.trigger(AutoBackupTrigger.resume),
          AutoBackupResult.notDue);
      expect(runs, 0);

      await lastBackup(const Duration(hours: 24));
      expect(await auto.trigger(AutoBackupTrigger.resume),
          AutoBackupResult.backedUp);
      expect(runs, 1);
      // Just backed up: the next check has nothing to do.
      expect(await auto.trigger(AutoBackupTrigger.resume),
          AutoBackupResult.notDue);
      expect(runs, 1);
    });

    test('no cloud backup yet counts as due', () async {
      expect(await auto.trigger(AutoBackupTrigger.appOpen),
          AutoBackupResult.backedUp);
    });

    test('close day runs even right after a backup', () async {
      await lastBackup(const Duration(hours: 1));
      expect(await auto.trigger(AutoBackupTrigger.closeDay),
          AutoBackupResult.backedUp);
      expect(runs, 1);
      expect(schedule.pending, isFalse, reason: 'cleared by the success');
    });

    test('a failed close-day backup is retried after the back-off', () async {
      await lastBackup(const Duration(hours: 1));
      outcomes = [CloudRunOutcome.offline];
      expect(await auto.trigger(AutoBackupTrigger.closeDay),
          AutoBackupResult.offline);
      expect(schedule.pending, isTrue);
      now = now.add(const Duration(minutes: 10));
      expect(await auto.trigger(AutoBackupTrigger.resume),
          AutoBackupResult.waiting);
      now = now.add(const Duration(minutes: 5));
      expect(await auto.trigger(AutoBackupTrigger.resume),
          AutoBackupResult.backedUp,
          reason: 'still due (the closed day), back-off over');
      expect(runs, 2);
      expect(schedule.failures, 0);
    });

    test('never a tight loop: failures wait 15 min, 1 h, 4 h, 12 h, 24 h',
        () async {
      outcomes = List.filled(6, CloudRunOutcome.offline, growable: true);
      final waits = <Duration>[];
      for (var i = 0; i < 6; i++) {
        expect(await auto.trigger(AutoBackupTrigger.resume),
            AutoBackupResult.offline);
        final retry = schedule.retryAt!;
        waits.add(retry.difference(now));
        // Every resume before the retry time does nothing at all.
        for (final d in [Duration.zero, const Duration(minutes: 1)]) {
          now = now.add(d);
          expect(await auto.trigger(AutoBackupTrigger.resume),
              AutoBackupResult.waiting);
        }
        now = retry;
      }
      expect(runs, 6);
      expect(waits, [
        const Duration(minutes: 15),
        const Duration(hours: 1),
        const Duration(hours: 4),
        const Duration(hours: 12),
        const Duration(hours: 24),
        const Duration(hours: 24),
      ]);
      // And iOS is asked to come back at the retry time, not sooner.
      expect(bg.scheduledAt, schedule.retryAt);
      // A success resets the back-off.
      expect(await auto.trigger(AutoBackupTrigger.resume),
          AutoBackupResult.backedUp);
      expect(schedule.failures, 0);
      expect(bg.scheduledAt, now.add(kAutoBackupEvery));
    });

    test('nothing runs unless on, subscribed and unlocked', () async {
      on = false;
      expect(await auto.trigger(AutoBackupTrigger.appOpen),
          AutoBackupResult.ineligible);
      on = true;
      await status.setAccess('read');
      expect(await auto.trigger(AutoBackupTrigger.closeDay),
          AutoBackupResult.ineligible);
      await status.clear(); // signed out
      expect(await auto.trigger(AutoBackupTrigger.background),
          AutoBackupResult.ineligible);
      await status.setAccess('upload');
      key = false;
      expect(await auto.trigger(AutoBackupTrigger.resume),
          AutoBackupResult.ineligible);
      expect(runs, 0);
      expect(bg.schedules, 0);
      expect(bg.cancels, 1, reason: 'withdrawn once, not on every check');
    });

    test('an upload already running: the trigger does nothing', () async {
      uploading = true;
      expect(await auto.trigger(AutoBackupTrigger.closeDay),
          AutoBackupResult.busy);
      expect(runs, 0);
    });

    test('background wake: runs when due, then asks for the next day',
        () async {
      await lastBackup(const Duration(hours: 2));
      expect(await auto.onBackgroundWake(), isTrue);
      expect(runs, 0, reason: 'not due');
      expect(bg.scheduledAt, now.add(const Duration(hours: 22)));
      await lastBackup(const Duration(hours: 25));
      expect(await auto.onBackgroundWake(), isTrue);
      expect(runs, 1);
      expect(bg.scheduledAt, now.add(kAutoBackupEvery));
      outcomes = [CloudRunOutcome.failed];
      await lastBackup(const Duration(hours: 25));
      expect(await auto.onBackgroundWake(), isFalse);
    });
  });

  group('with the real controller and upload', () {
    late FakeSupabase server;
    late MemorySecureStore store;
    late Directory work;
    late MemoryBackgroundScheduler bg;
    late ProviderContainer c;

    setUp(() async {
      server = FakeSupabase();
      store = MemorySecureStore();
      bg = MemoryBackgroundScheduler();
      work = Directory.systemTemp.createTempSync('cloud_auto');
      debugCloudBuildOverride = true;
      debugCloudPlatform = 'ios';
      debugCloudControllersCreated = 0;
      c = ProviderContainer(overrides: [
        settingsBoxProvider.overrideWithValue(settings),
        cloudConfigProvider.overrideWithValue(kFakeConfig),
        cloudHttpClientProvider.overrideWith((_) => server.client),
        cloudSecureStoreProvider.overrideWithValue(store),
        cloudWorkDirProvider.overrideWithValue(() async => work),
        cloudBillingFactoryProvider.overrideWithValue(FakeBilling.new),
        cloudKeyManagerProvider.overrideWithValue(const KeyManager()),
        cloudKdfParamsProvider.overrideWithValue(KdfParams.testing),
        cloudSnapshotProvider.overrideWithValue((dir) async =>
            File('${dir.path}/snap.zip')..writeAsBytesSync(Uint8List(5000))),
        cloudBackgroundSchedulerProvider.overrideWithValue(bg),
        cloudShopIsEmptyProvider.overrideWithValue(() async => false),
      ]);
      await settings.put(kFeaturesKey, {Feature.cloudBackup.name: true});
    });

    tearDown(() {
      c.dispose();
      debugCloudBuildOverride = null;
      debugCloudPlatform = null;
      if (work.existsSync()) work.deleteSync(recursive: true);
    });

    Future<void> signedInUnlocked() async {
      final keys = await const KeyManager()
          .createKeys('a good passphrase', params: KdfParams.testing);
      server.envelope = {'user_id': kFakeUserId, ...keys.envelope.toJson()};
      store.items[CloudSecrets.session] = jsonEncode(server.serverSession());
      store.items[CloudSecrets.masterKey] =
          await cachedKeyEntry(keys.masterKey);
      await settings.put(kCloudKeychainOwnedKey, true);
      await status.setAccess('upload');
    }

    AutoCloudBackup auto() {
      final sub = c.listen(cloudAutoBackupProvider, (_, __) {});
      addTearDown(sub.close);
      return sub.read();
    }

    test('uploads through THE upload, marked automatic', () async {
      await signedInUnlocked();
      expect(await auto().trigger(AutoBackupTrigger.appOpen),
          AutoBackupResult.backedUp);
      expect(server.uploadKinds, ['auto']);
      expect(server.backups, hasLength(1));
      expect(status.lastBackupAt, isNotNull);
      expect(status.lastError, isNull);
      expect(c.read(cloudUploadStateProvider).running, isFalse);
      expect(bg.scheduledAt, isNotNull);
    });

    test('signed out, or the key not on this device: no request at all',
        () async {
      await status.setAccess('upload'); // a stale cache
      expect(await auto().trigger(AutoBackupTrigger.appOpen),
          AutoBackupResult.ineligible);
      await settings.put(kCloudKeychainOwnedKey, true);
      store.items[CloudSecrets.session] = jsonEncode(server.serverSession());
      expect(await auto().trigger(AutoBackupTrigger.closeDay),
          AutoBackupResult.ineligible,
          reason: 'locked: no key here');
      expect(server.count, 0);
      expect(debugCloudControllersCreated, 0);
    });

    test('the switch off: nothing, even with everything else in place',
        () async {
      await signedInUnlocked();
      await settings.put(kFeaturesKey, {Feature.cloudBackup.name: false});
      expect(await auto().trigger(AutoBackupTrigger.appOpen),
          AutoBackupResult.ineligible);
      expect(server.count, 0);
      expect(store.reads, 0, reason: 'not even the Keychain');
    });

    test('no internet: gives up after one quick try and backs off', () async {
      await signedInUnlocked();
      server.offline = true;
      final a = auto();
      expect(
          await a.trigger(AutoBackupTrigger.resume), AutoBackupResult.offline);
      final tries = server.count;
      expect(tries, lessThanOrEqualTo(1), reason: 'the first call failed');
      expect(status.lastError, kCloudReasonOffline,
          reason: 'the icon shows it');
      expect(schedule.failures, 1);
      expect(
          await a.trigger(AutoBackupTrigger.resume), AutoBackupResult.waiting);
      expect(server.count, tries, reason: 'no retry inside the back-off');
    });

    test('the subscription ended on the server: nothing uploaded', () async {
      await signedInUnlocked();
      server.access = 'read';
      expect(await auto().trigger(AutoBackupTrigger.appOpen),
          AutoBackupResult.ineligible);
      expect(server.uploadKinds, isEmpty);
      expect(status.access, 'read', reason: 'later checks stop locally');
    });

    test('a manual backup also ends the back-off and the closed-day flag',
        () async {
      await signedInUnlocked();
      await schedule.failed(DateTime.now());
      await schedule.markPending();
      expect((await runCloudBackup(c)).error, isNull);
      expect(schedule.failures, 0);
      expect(schedule.retryAt, isNull);
      expect(schedule.pending, isFalse);
    });

    test(
        'the sample shop: Back up now refuses from the icon and the screen; '
        'nothing is uploaded', () async {
      await signedInUnlocked();
      addTearDown(() => settings.delete(kSampleShopKey));
      await c.read(settingsProvider.notifier).setSampleShop('US');

      // The sales-screen icon: refused before anything starts.
      final r = await runCloudBackup(c);
      expect(r.ran, isTrue, reason: 'the tap is answered, not ignored');
      expect(r.error, kCloudSampleShop);
      expect(server.count, 0, reason: 'no request at all');
      expect(c.read(cloudUploadStateProvider).running, isFalse);

      // The Cloud backup screen: the controller itself refuses.
      final sub = c.listen(cloudControllerProvider, (_, __) {});
      addTearDown(sub.close);
      final ctl = sub.read();
      await ctl.ready;
      expect(ctl.stage, CloudStage.ready);
      expect(await ctl.backUpNow(), isFalse);
      expect(ctl.error, kCloudSampleShop);
      expect(await ctl.backUpNow(includePhotos: false), isFalse);
      expect(server.uploadKinds, isEmpty);
      expect(c.read(cloudUploadStateProvider).running, isFalse,
          reason: 'the slot is free again');

      // The real shop backs up as before.
      await c.read(settingsProvider.notifier).setSampleShop(null);
      expect(await ctl.backUpNow(), isTrue);
      expect(server.uploadKinds, ['manual']);
    });

    test('never overlaps a manual tap, either way round', () async {
      await signedInUnlocked();
      final a = auto();
      // A tap first: the automatic one is skipped.
      final manual = runCloudBackup(c);
      expect(c.read(cloudUploadStateProvider).running, isTrue);
      expect(
          await a.trigger(AutoBackupTrigger.closeDay), AutoBackupResult.busy);
      expect((await manual).ran, isTrue);
      expect(server.uploadKinds, ['manual']);

      // Automatic first: the tap is ignored.
      await schedule.markPending();
      final automatic = a.trigger(AutoBackupTrigger.closeDay);
      await pumpEventQueueUntil(() => c.read(cloudUploadStateProvider).running);
      expect((await runCloudBackup(c)).ran, isFalse);
      expect(await automatic, AutoBackupResult.backedUp);
      expect(server.uploadKinds, ['manual', 'auto']);
      expect(c.read(cloudUploadStateProvider).running, isFalse);
    });
  });

  group('the app host', () {
    late FakeSupabase server;
    late MemorySecureStore store;
    late Directory work;
    late MemoryBackgroundScheduler bg;

    setUp(() async {
      server = FakeSupabase();
      store = MemorySecureStore();
      bg = MemoryBackgroundScheduler();
      work = Directory.systemTemp.createTempSync('cloud_host');
      debugCloudBuildOverride = true;
      debugCloudPlatform = 'ios';
      debugCloudControllersCreated = 0;
    });

    tearDown(() {
      debugCloudBuildOverride = null;
      debugCloudPlatform = null;
      if (work.existsSync()) work.deleteSync(recursive: true);
    });

    Future<void> setFeature(bool on) =>
        settings.put(kFeaturesKey, {Feature.cloudBackup.name: on});

    Future<void> signedInUnlocked() async {
      final keys = await const KeyManager()
          .createKeys('a good passphrase', params: KdfParams.testing);
      server.envelope = {'user_id': kFakeUserId, ...keys.envelope.toJson()};
      store.items[CloudSecrets.session] = jsonEncode(server.serverSession());
      store.items[CloudSecrets.masterKey] =
          await cachedKeyEntry(keys.masterKey);
      await settings.put(kCloudKeychainOwnedKey, true);
      await status.setAccess('upload');
    }

    final closeDay = find.byKey(const ValueKey('close-day'));

    Future<void> pumpHost(WidgetTester tester,
        {Future<File> Function(Directory)? snapshot}) async {
      await tester.pumpWidget(ProviderScope(
        overrides: [
          settingsBoxProvider.overrideWithValue(settings),
          cloudConfigProvider.overrideWithValue(kFakeConfig),
          cloudHttpClientProvider.overrideWith((_) => server.client),
          cloudSecureStoreProvider.overrideWithValue(store),
          cloudWorkDirProvider.overrideWithValue(() async => work),
          cloudBillingFactoryProvider.overrideWithValue(FakeBilling.new),
          cloudKeyManagerProvider.overrideWithValue(const KeyManager()),
          cloudKdfParamsProvider.overrideWithValue(KdfParams.testing),
          cloudSnapshotProvider.overrideWithValue(snapshot ??
              (dir) async => File('${dir.path}/snap.zip')
                ..writeAsBytesSync(Uint8List(5000))),
          cloudLastChangeProvider.overrideWith((_) => Stream.value(null)),
          cloudBackgroundSchedulerProvider.overrideWithValue(bg),
          cloudShopIsEmptyProvider.overrideWithValue(() async => false),
        ],
        child: MaterialApp(
          builder: (_, child) => cloudBackupHost(child: child!),
          home: Scaffold(
            appBar: AppBar(actions: [cloudBackupStatusButton()]),
            body: Builder(
              builder: (context) => TextButton(
                  key: const ValueKey('close-day'),
                  onPressed: () => cloudBackupAfterCloseDay(context),
                  child: const Text('Close day')),
            ),
          ),
        ),
      ));
      await tester.pump();
    }

    Future<void> unmount(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    }

    testWidgets('opens: backs up after the open delay when a day old',
        (tester) async {
      await setFeature(true);
      await tester.runAsync(signedInUnlocked);
      await status.backedUp(DateTime.now().subtract(const Duration(hours: 25)));
      await pumpHost(tester);
      expect(bg.attached, isTrue);
      expect(bg.scheduledAt, isNotNull, reason: 'iOS asked for a daily run');
      expect(server.count, 0, reason: 'nothing at once');
      await tester.pump(kAutoBackupOpenDelay);
      await pumpUntil(tester, () => server.uploadKinds.isNotEmpty);
      await pumpUntil(tester,
          () => !tester.container().read(cloudUploadStateProvider).running);
      expect(server.uploadKinds, ['auto']);
      await tester.pump();
      expect(find.byKey(const ValueKey('cloud-icon-backedUp')), findsOneWidget,
          reason: 'the icon reflects the automatic run');
      await unmount(tester);
    });

    testWidgets('opens less than 24 h after the last backup: nothing',
        (tester) async {
      await setFeature(true);
      await tester.runAsync(signedInUnlocked);
      await status.backedUp(DateTime.now().subtract(const Duration(hours: 3)));
      await pumpHost(tester);
      await tester.pump(kAutoBackupOpenDelay);
      await tester.pump(const Duration(seconds: 1));
      expect(server.count, 0);
      expect(debugCloudControllersCreated, 0);
      await unmount(tester);
    });

    testWidgets('coming back to the front runs the check', (tester) async {
      await setFeature(true);
      await tester.runAsync(signedInUnlocked);
      await status.backedUp(DateTime.now().subtract(const Duration(hours: 3)));
      await pumpHost(tester);
      final b = tester.binding;
      // Away for a day.
      b.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      b.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      b.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await status.backedUp(DateTime.now().subtract(const Duration(hours: 25)));
      b.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      b.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      b.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await pumpUntil(tester, () => server.uploadKinds.isNotEmpty);
      await pumpUntil(tester,
          () => !tester.container().read(cloudUploadStateProvider).running);
      expect(server.uploadKinds, ['auto']);
      await unmount(tester);
    });

    testWidgets('close day backs up; iOS background wake runs the same way',
        (tester) async {
      await setFeature(true);
      await tester.runAsync(signedInUnlocked);
      await status.backedUp(DateTime.now().subtract(const Duration(hours: 1)));
      await pumpHost(tester);
      await tester.tap(closeDay);
      await pumpUntil(tester, () => server.uploadKinds.length == 1);
      await pumpUntil(tester,
          () => !tester.container().read(cloudUploadStateProvider).running);

      // A day later iOS wakes the app.
      await status.backedUp(DateTime.now().subtract(const Duration(hours: 25)));
      bool? ok;
      unawaited(bg.wake().then((r) => ok = r));
      await pumpUntil(tester, () => ok != null);
      expect(ok, isTrue);
      expect(server.uploadKinds, ['auto', 'auto']);
      await unmount(tester);
      expect(bg.attached, isFalse, reason: 'detached with the app');
      expect(bg.cancels, 0, reason: 'still on: the request stays');
    });

    testWidgets('switch off from the start: nothing registered or scheduled',
        (tester) async {
      await setFeature(false);
      await tester.runAsync(signedInUnlocked);
      await pumpHost(tester);
      await tester.tap(closeDay);
      await tester.pump(kAutoBackupOpenDelay);
      await tester.pump(const Duration(seconds: 1));
      expect(bg.calls, isEmpty);
      expect(server.count, 0);
      expect(debugCloudControllersCreated, 0);
      await unmount(tester);
    });

    testWidgets('turning the switch off withdraws the iOS request',
        (tester) async {
      await setFeature(true);
      await tester.runAsync(signedInUnlocked);
      await status.backedUp(DateTime.now());
      await pumpHost(tester);
      expect(bg.attached, isTrue);
      await tester
          .container()
          .read(settingsProvider.notifier)
          .setFeature(Feature.cloudBackup, false);
      await tester.pump();
      expect(bg.attached, isFalse);
      expect(bg.calls.last, 'cancel');
      await tester.pump(kAutoBackupOpenDelay);
      expect(server.count, 0);
      await unmount(tester);
    });

    testWidgets('turning the switch off stops a running upload',
        (tester) async {
      await setFeature(true);
      await tester.runAsync(signedInUnlocked);
      await status.backedUp(DateTime.now());
      final gate = Completer<void>();
      await pumpHost(tester, snapshot: (dir) async {
        await gate.future;
        return File('${dir.path}/snap.zip')..writeAsBytesSync(Uint8List(5000));
      });
      final c = tester.container();
      late Future<({bool ran, String? error})> run;
      await tester.runAsync(() async {
        run = runCloudBackup(c);
        await Future<void>.delayed(const Duration(milliseconds: 20));
      });
      expect(c.read(cloudUploadStateProvider).running, isTrue);
      await c
          .read(settingsProvider.notifier)
          .setFeature(Feature.cloudBackup, false);
      await tester.pump();
      expect(c.read(cloudUploadStateProvider).cancelRequested, isTrue);
      gate.complete();
      final r = await tester.runAsync(() => run);
      expect(r!.error, kCloudStopped);
      expect(server.uploadKinds, isEmpty);
      expect(server.backups, isEmpty);
      await unmount(tester);
    });

    for (final (name, android) in [
      ('Android', true),
      ('offline build', false)
    ]) {
      testWidgets('$name: nothing registered, nothing runs', (tester) async {
        if (android) {
          debugCloudPlatform = 'android';
        } else {
          debugCloudBuildOverride = false;
        }
        await setFeature(true);
        await tester.runAsync(signedInUnlocked);
        await pumpHost(tester);
        await tester.tap(closeDay);
        await tester.pump(kAutoBackupOpenDelay);
        await tester.pump(const Duration(seconds: 1));
        expect(bg.calls, isEmpty);
        expect(server.count, 0);
        expect(debugCloudControllersCreated, 0);
        await unmount(tester);
      });
    }

    testWidgets('the Cloud backup screen says "about daily" and when',
        (tester) async {
      await setFeature(true);
      await tester.runAsync(signedInUnlocked);
      final at = DateTime.now().subtract(const Duration(hours: 2));
      await status.backedUp(at);
      await tester.pumpWidget(ProviderScope(
        overrides: [
          settingsBoxProvider.overrideWithValue(settings),
          cloudConfigProvider.overrideWithValue(kFakeConfig),
          cloudHttpClientProvider.overrideWith((_) => server.client),
          cloudSecureStoreProvider.overrideWithValue(store),
          cloudWorkDirProvider.overrideWithValue(() async => work),
          cloudBillingFactoryProvider.overrideWithValue(FakeBilling.new),
          cloudKeyManagerProvider.overrideWithValue(const KeyManager()),
          cloudKdfParamsProvider.overrideWithValue(KdfParams.testing),
          cloudBackgroundSchedulerProvider.overrideWithValue(bg),
          cloudShopIsEmptyProvider.overrideWithValue(() async => false),
        ],
        child: MaterialApp(
            home: Scaffold(
                body: SingleChildScrollView(
                    child: CloudBackupSection(restoreZip: (_) async {})))),
      ));
      final c = tester.container().read(cloudControllerProvider);
      await pumpUntil(tester, () => c.stage == CloudStage.ready);
      await tester.pump();
      expect(find.text(kCloudAutoLine), findsOneWidget);
      expect(find.text(cloudLastBackupLine(at)), findsOneWidget);
      expect(cloudLastBackupLine(null), 'Last cloud backup: none yet');
      await unmount(tester);
    });
  });
}

extension on WidgetTester {
  ProviderContainer container() =>
      ProviderScope.containerOf(element(find.byType(MaterialApp)));
}

Future<void> pumpEventQueueUntil(bool Function() done) async {
  for (var i = 0; i < 1000 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
  expect(done(), isTrue);
}
