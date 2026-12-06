import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:sign_in_with_apple/sign_in_with_apple.dart'
    show SignInWithAppleButton, SignInWithAppleButtonStyle;

import 'package:pos_app/core/build_flags.dart';
import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/features/cloud_backup/cloud_backup_entry.dart';
import 'package:pos_app/features/cloud_backup/config.dart';
import 'package:pos_app/features/cloud_backup/data/secure_store.dart';
import 'package:pos_app/features/cloud_backup/presentation/cloud_backup_section.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_controller.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_providers.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_status.dart';

import '../../_support/temp_hive.dart';
import '../../app_root_retry_test.dart' show pumpUntil;
import 'cloud_test_support.dart';
import 'fake_supabase.dart';

/// The Cloud backup section end to end, with a fake project, a fake store
/// and an in-memory Keychain: Sign in with Apple, subscribe at the store's
/// price, back up, restore through the app's own restore, and delete the
/// account. There is no passphrase, no recovery words and no key step.
void main() {
  late Box<dynamic> settings;
  late FakeSupabase server;
  late FakeBilling billing;
  late MemorySecureStore store;
  late Directory work;
  late FakeAppleSignIn apple;
  late Uint8List zipBytes;
  final restored = <Uint8List>[];
  // What each restore was told: the origin line (from the backup's own
  // manifest) and the warning.
  final origins = <(String?, bool)>[];

  setUp(() async {
    settings = await openTempSettingsBox();
    server = FakeSupabase(access: 'none');
    billing = FakeBilling();
    store = MemorySecureStore();
    apple = FakeAppleSignIn();
    work = Directory.systemTemp.createTempSync('cloud_ui');
    zipBytes = backupZipBytes(
        deviceName: 'iPhone or iPad', madeAt: DateTime.now(), padding: 40000);
    restored.clear();
    origins.clear();
    debugCloudBuildOverride = true;
    debugCloudPlatform = 'ios';
  });

  tearDown(() {
    debugCloudBuildOverride = null;
    debugCloudPlatform = null;
    if (work.existsSync()) work.deleteSync(recursive: true);
  });

  Future<ProviderContainer> pump(WidgetTester tester,
      {CloudConfig config = kFakeConfig,
      bool on = true,
      ThemeData? theme}) async {
    await settings.put(kFeaturesKey, {Feature.cloudBackup.name: on});
    final c = ProviderContainer(overrides: [
      settingsBoxProvider.overrideWithValue(settings),
      cloudConfigProvider.overrideWithValue(config),
      cloudHttpClientProvider.overrideWith((_) => server.client),
      cloudSecureStoreProvider.overrideWithValue(store),
      cloudWorkDirProvider.overrideWithValue(() async => work),
      cloudBillingFactoryProvider.overrideWithValue(() => billing),
      cloudAppleSignInProvider.overrideWithValue(apple),
      cloudSnapshotProvider.overrideWithValue(fakeSnapshot(bytes: zipBytes)),
      cloudInspectZipProvider.overrideWithValue(inspectBackupZip),
    ]);
    addTearDown(c.dispose);
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: c,
      child: MaterialApp(
        theme: theme,
        home: Scaffold(
          body: ListView(children: [
            cloudBackupSection(
                restoreZip: (zip, {origin, warning = false}) async {
              origins.add((origin, warning));
              restored.add(zip.readAsBytesSync());
            }),
          ]),
        ),
      ),
    ));
    return c;
  }

  // Real file IO runs on the real clock between frames.
  Future<void> waitFor(WidgetTester tester, Finder f) =>
      pumpUntil(tester, () => f.evaluate().isNotEmpty);

  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.ensureVisible(f);
    await tester.pump();
    await tester.tap(f);
    await tester.pump();
  }

  testWidgets('switched off: nothing is built and nothing is created',
      (tester) async {
    debugCloudControllersCreated = 0;
    await pump(tester, on: false);
    expect(find.byKey(const ValueKey('cloud-backup-section')), findsNothing);
    expect(debugCloudControllersCreated, 0);
    expect(store.reads, 0);
    expect(server.count, 0);
  });

  testWidgets('no anon key: "Not configured", no request', (tester) async {
    await pump(tester,
        config: const CloudConfig(supabaseUrl: kFakeUrl, anonKey: ''));
    await waitFor(tester, find.text(kCloudNotConfigured));
    expect(server.count, 0);
  });

  final appleButton = find.byKey(const ValueKey('cloud-apple-sign-in'));

  testWidgets(
      'signed out: Sign in with Apple is the only action (no email form), '
      'black on a light screen, 44 high', (tester) async {
    final semantics = tester.ensureSemantics();
    await pump(tester);
    await waitFor(tester, appleButton);
    expect(find.byType(TextField), findsNothing);
    expect(find.byType(FilledButton), findsNothing);
    expect(find.byType(SignInWithAppleButton), findsOneWidget);
    expect(find.bySemanticsLabel(kCloudAppleSignIn), findsOneWidget);
    expect(tester.widget<SignInWithAppleButton>(appleButton).style,
        SignInWithAppleButtonStyle.black);
    expect(tester.getSize(appleButton).height, 44);
    expect(server.count + apple.shown, 0, reason: 'nothing until the tap');
    // Said plainly before anyone signs in: where the backups are kept.
    expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('cloud-stored-plain')))
            .data,
        'Your backups are stored on our server. They are sent over an encrypted '
        'connection and are not encrypted by the app.');
    semantics.dispose();
  });

  testWidgets('dark theme: the white Apple button', (tester) async {
    await pump(tester, theme: ThemeData(brightness: Brightness.dark));
    await waitFor(tester, appleButton);
    expect(tester.widget<SignInWithAppleButton>(appleButton).style,
        SignInWithAppleButtonStyle.white);
  });

  testWidgets('closing the Apple sheet: no message, still signed out',
      (tester) async {
    await pump(tester);
    await waitFor(tester, appleButton);
    apple.cancel();
    await tap(tester, appleButton);
    await tester.pump();
    expect(apple.shown, 1);
    expect(find.byKey(const ValueKey('cloud-error')), findsNothing);
    expect(appleButton, findsOneWidget);
    expect(server.count, 0);
  });

  testWidgets('Apple fails: a short message under the button', (tester) async {
    await pump(tester);
    await waitFor(tester, appleButton);
    apple.fail();
    await tap(tester, appleButton);
    await waitFor(tester, find.byKey(const ValueKey('cloud-error')));
    expect(find.text(kCloudAppleFailed), findsOneWidget);
    expect(appleButton, findsOneWidget);
  });

  testWidgets('offline: the usual offline message', (tester) async {
    await pump(tester);
    await waitFor(tester, appleButton);
    server.offline = true;
    await tap(tester, appleButton);
    await waitFor(tester, find.text(kCloudOffline));
    expect(appleButton, findsOneWidget);
  });

  /// Signed in on a device that has backed up before, with one listed
  /// backup whose file is [bytes].
  Future<void> signedInWith(String id, Uint8List bytes, DateTime listed,
      {String? sha}) async {
    server.access = 'upload';
    store.items[CloudSecrets.session] = jsonEncode(server.serverSession());
    await settings.put(kCloudKeychainOwnedKey, true);
    await settings.put(kCloudDeviceHistoryKey, true);
    server.objects['$kFakeUserId/$id.opcb'] = bytes;
    server.backups.add({
      'id': id,
      'object_path': '$kFakeUserId/$id.opcb',
      'size_bytes': bytes.length,
      'kind': 'manual',
      'device_id': '99999999-9999-4999-8999-999999999999',
      'device_name': 'Old iPad',
      'created_at': listed.toIso8601String(),
      'sha256': sha ?? sha256OfBytes(bytes),
    });
  }

  const idA = 'aaaaaaaa-0000-4000-8000-00000000000a';

  testWidgets(
      "a backup whose own date is not the listed one: the final "
      "confirmation warns with the manifest's date and device", (tester) async {
    // The list says Nov 20; the file was made on Nov 17 on "Back office".
    final made = DateTime.utc(2026, 11, 17, 10);
    final listed = DateTime.utc(2026, 11, 20, 10);
    final bytes = backupZipBytes(madeAt: made, deviceName: 'Back office');
    await signedInWith(idA, bytes, listed);
    // This device backed up on Nov 25; the newest listed is Nov 20.
    await settings.put(
        kCloudLastBackupAtKey, DateTime.utc(2026, 11, 25).toIso8601String());

    await pump(tester);
    final row = find.byKey(const ValueKey('cloud-restore-$idA'));
    await waitFor(tester, row);
    // The missing-backups hint: shown on the list...
    expect(find.byKey(const ValueKey('cloud-missing-backups')), findsOneWidget);
    expect(find.text(kCloudMissingBackups), findsOneWidget);

    // ...and in the first dialog, which says it is the list's information.
    await tap(tester, row);
    await tester.pumpAndSettle();
    final first = tester
        .widget<Text>(find.byKey(const ValueKey('cloud-restore-confirm-text')))
        .data!;
    expect(first, startsWith('From the list: Old iPad, '));
    expect(first, contains(kCloudMissingBackups));
    await tap(tester, find.byKey(const ValueKey('cloud-restore-confirm')));

    // Downloaded and checked: no second cloud dialog, and no key screen.
    // The app's own restore confirmation is the final one, and it gets the
    // manifest's date and device with the warning (it then defaults to
    // Cancel; see test/features/backup/restore_confirm_origin_test.dart).
    await pumpUntil(tester, () => origins.isNotEmpty);
    final (origin, warning) = origins.single;
    expect(
        origin,
        cloudDateMismatchText(
            made: made.toLocal(),
            device: 'Back office',
            listed: listed.toLocal()));
    expect(
        origin,
        allOf(startsWith('This backup was made on '), contains('Back office'),
            endsWith('Restore it anyway?')));
    expect(warning, isTrue);
    expect(restored.single, bytes);
    await pumpUntil(tester, () => work.listSync().isEmpty);
  });

  testWidgets(
      'a backup whose manifest names no device: the final confirmation '
      "shows the list's device, labelled as from the list", (tester) async {
    final made = DateTime.utc(2026, 11, 20, 9, 30);
    final bytes = backupZipBytes(madeAt: made, deviceName: null);
    await signedInWith(idA, bytes, DateTime.utc(2026, 11, 20, 10));
    await pump(tester);
    final row = find.byKey(const ValueKey('cloud-restore-$idA'));
    await waitFor(tester, row);
    await tap(tester, row);
    await tester.pumpAndSettle();
    await tap(tester, find.byKey(const ValueKey('cloud-restore-confirm')));
    await pumpUntil(tester, () => origins.isNotEmpty);
    final (origin, warning) = origins.single;
    expect(origin, startsWith('This backup was made on '));
    expect(origin, endsWith('. Device (from the list): Old iPad.'));
    expect(warning, isFalse);
  });

  testWidgets(
      'a damaged download: "This backup is damaged and can\'t be '
      'restored.", nothing restored, nothing left on the device',
      (tester) async {
    final bytes = backupZipBytes();
    await signedInWith(idA, bytes, DateTime.utc(2026, 11, 20, 10));
    // The stored file is not the one that was uploaded.
    final bad = Uint8List.fromList(bytes);
    bad[bad.length ~/ 2] ^= 0x01;
    server.objects['$kFakeUserId/$idA.opcb'] = bad;
    await pump(tester);
    final row = find.byKey(const ValueKey('cloud-restore-$idA'));
    await waitFor(tester, row);
    await tap(tester, row);
    await tester.pumpAndSettle();
    await tap(tester, find.byKey(const ValueKey('cloud-restore-confirm')));
    await waitFor(tester, find.byKey(const ValueKey('cloud-error')));
    expect(find.text("This backup is damaged and can't be restored."),
        findsOneWidget);
    expect(restored, isEmpty);
    expect(origins, isEmpty);
    await pumpUntil(tester, () => work.listSync().isEmpty);
  });

  testWidgets(
      'a backup from a newer version of the app: refused, nothing restored',
      (tester) async {
    final bytes = backupZipBytes(schemaVersion: 9999);
    await signedInWith(idA, bytes, DateTime.utc(2026, 11, 20, 10));
    await pump(tester);
    final row = find.byKey(const ValueKey('cloud-restore-$idA'));
    await waitFor(tester, row);
    await tap(tester, row);
    await tester.pumpAndSettle();
    await tap(tester, find.byKey(const ValueKey('cloud-restore-confirm')));
    await waitFor(tester, find.text(kCloudNewerBackup));
    expect(restored, isEmpty);
    await pumpUntil(tester, () => work.listSync().isEmpty);
  });

  testWidgets('the whole flow', (tester) async {
    await pump(tester);
    await waitFor(tester, appleButton);
    expect(server.count, 0, reason: 'nothing until the user asks');

    // One tap: Sign in with Apple.
    await tap(tester, appleButton);

    // Subscribe: the store's prices, never hard-coded ones.
    await waitFor(tester, find.text(r'$0.99 / month'));
    expect(apple.shown, 1);
    expect(find.text(r'$9.99 / year'), findsOneWidget);
    expect(find.text('Signed in as $kFakeAppleSub@privaterelay.appleid.com'),
        findsOneWidget);
    await tap(
        tester,
        find.byKey(
            const ValueKey('cloud-plan-${CloudConfig.monthlyProductId}')));
    expect(billing.bought.single.$2, kFakeUserId);

    // No key step: no passphrase field, no recovery words, nothing to
    // unlock. Subscribed means ready.
    // Ready: back up now.
    await waitFor(tester, find.byKey(const ValueKey('cloud-back-up-now')));
    expect(find.byType(TextField), findsNothing);
    expect(find.byKey(const ValueKey('cloud-set-key')), findsNothing);
    expect(find.byKey(const ValueKey('cloud-unlock')), findsNothing);
    expect(find.textContaining('assphrase'), findsNothing);
    expect(find.textContaining('ecovery words'), findsNothing);
    expect(find.text(kCloudNoBackups), findsOneWidget);
    expect(find.text(kCloudNoBackupsBody), findsOneWidget);
    await tap(tester, find.byKey(const ValueKey('cloud-back-up-now')));
    await waitFor(tester, find.text('Restore'));
    expect(server.backups, hasLength(1));

    // Restore: confirm (which device, when), download, check, then the
    // app's own restore.
    await tap(tester, find.text('Restore'));
    await tester.pumpAndSettle();
    expect(
        tester
            .widget<Text>(
                find.byKey(const ValueKey('cloud-restore-confirm-text')))
            .data,
        isNot(contains('another device')),
        reason: 'made here');
    await tap(tester, find.byKey(const ValueKey('cloud-restore-confirm')));
    await pumpUntil(tester, () => restored.isNotEmpty);
    expect(restored.single, zipBytes);
    // The final confirmation always shows the date and device from the
    // backup's own manifest, even when they match the list.
    final (origin, warning) = origins.single;
    expect(origin, startsWith('This backup was made on '));
    expect(origin, matches(RegExp(r'^This backup was made on .+ on .+\.$')));
    expect(origin, endsWith(' on iPhone or iPad.'));
    expect(warning, isFalse);

    // A lapsed subscription: restore only.
    server.access = 'read';
    final c = ProviderScope.containerOf(
        tester.element(find.byKey(const ValueKey('cloud-backup-section'))));
    await tester.runAsync(() => c.read(cloudControllerProvider).refresh());
    await waitFor(tester, find.byKey(const ValueKey('cloud-read-only')));
    final button = tester.widget<FilledButton>(find.ancestor(
        of: find.text(kCloudBackUpNow), matching: find.byType(FilledButton)));
    expect(button.onPressed, isNull);

    // Delete account: confirm, Sign in with Apple again, then everything
    // goes, and the Apple code goes with the request (token revocation).
    await tap(tester, find.byKey(const ValueKey('cloud-account-menu')));
    await tester.pumpAndSettle();
    await tap(tester, find.text(kCloudDeleteAccount).last);
    await tester.pumpAndSettle();
    expect(find.text(kCloudDeleteTitle), findsOneWidget);
    expect(find.text(kCloudDeleteBody), findsOneWidget);
    await tap(tester, find.byKey(const ValueKey('cloud-delete-confirm')));
    await waitFor(tester, find.byKey(const ValueKey('cloud-deleted-note')));
    expect(apple.shown, 2);
    expect(server.deleteBodies.single,
        {'apple_authorization_code': 'apple-code-2'});
    expect(server.deleted, isTrue);
    expect(store.items, isEmpty, reason: 'the sign-in is erased');
  });
}
