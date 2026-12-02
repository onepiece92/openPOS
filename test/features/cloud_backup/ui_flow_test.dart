import 'dart:io';
import 'dart:math';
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
import 'package:pos_app/features/cloud_backup/crypto/envelope.dart';
import 'package:pos_app/features/cloud_backup/crypto/kdf.dart';
import 'package:pos_app/features/cloud_backup/data/secure_store.dart';
import 'package:pos_app/features/cloud_backup/presentation/cloud_backup_section.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_controller.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_providers.dart';

import '../../_support/temp_hive.dart';
import '../../app_root_retry_test.dart' show pumpUntil;
import 'fake_supabase.dart';

/// The Cloud backup section end to end, with a fake project, a fake store
/// and an in-memory Keychain: Sign in with Apple, subscribe at the store's
/// price, set a passphrase and the 24 words, back up, restore through the
/// app's own restore, and delete the account.
void main() {
  late Box<dynamic> settings;
  late FakeSupabase server;
  late FakeBilling billing;
  late MemorySecureStore store;
  late Directory work;
  late FakeAppleSignIn apple;
  late Uint8List zipBytes;
  final restored = <Uint8List>[];

  setUp(() async {
    settings = await openTempSettingsBox();
    server = FakeSupabase(access: 'none');
    billing = FakeBilling();
    store = MemorySecureStore();
    apple = FakeAppleSignIn();
    work = Directory.systemTemp.createTempSync('cloud_ui');
    final r = Random(5);
    zipBytes = Uint8List.fromList(List.generate(40000, (_) => r.nextInt(256)));
    restored.clear();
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
      cloudKeyManagerProvider.overrideWithValue(const KeyManager()),
      cloudKdfParamsProvider.overrideWithValue(KdfParams.testing),
      cloudAppleSignInProvider.overrideWithValue(apple),
      cloudSnapshotProvider.overrideWithValue((dir) async =>
          File('${dir.path}/snap.zip')..writeAsBytesSync(zipBytes)),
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
            cloudBackupSection(restoreZip: (zip) async {
              restored.add(zip.readAsBytesSync());
            }),
          ]),
        ),
      ),
    ));
    return c;
  }

  // Real file IO and crypto run on the real clock between frames.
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

    // Passphrase and the 24 words.
    await waitFor(tester, find.byKey(const ValueKey('cloud-set-key')));
    await tap(tester, find.byKey(const ValueKey('cloud-set-key')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('key-pass')), 'too short');
    await tester.enterText(
        find.byKey(const ValueKey('key-pass-again')), 'too short');
    await tap(tester, find.byKey(const ValueKey('key-continue')));
    expect(find.text('Use at least 12 characters.'), findsWidgets);
    await tester.enterText(
        find.byKey(const ValueKey('key-pass')), 'a good passphrase');
    await tester.enterText(
        find.byKey(const ValueKey('key-pass-again')), 'a good passphrase');
    await tap(tester, find.byKey(const ValueKey('key-continue')));
    await waitFor(tester, find.byKey(const ValueKey('key-word-23')));
    final words = [
      for (var i = 0; i < 24; i++)
        (tester.widget<Chip>(find.byKey(ValueKey('key-word-$i'))).label as Text)
            .data!
            .split(' ')
            .last,
    ];
    expect(server.envelope, isNull, reason: 'nothing saved before the check');
    await tap(tester, find.byKey(const ValueKey('key-words-done')));
    final labels = [
      for (var i = 0; i < 3; i++)
        tester
            .widget<TextField>(find.byKey(ValueKey('key-check-$i')))
            .decoration!
            .labelText!,
    ];
    for (var i = 0; i < 3; i++) {
      await tester.enterText(find.byKey(ValueKey('key-check-$i')), 'wrong');
    }
    await tap(tester, find.byKey(const ValueKey('key-check-done')));
    expect(find.byKey(const ValueKey('key-problem')), findsOneWidget);
    for (var i = 0; i < 3; i++) {
      final n = int.parse(labels[i].split(' ').last);
      await tester.enterText(
          find.byKey(ValueKey('key-check-$i')), words[n - 1]);
    }
    await tap(tester, find.byKey(const ValueKey('key-check-done')));

    // Ready: back up now.
    await waitFor(tester, find.byKey(const ValueKey('cloud-back-up-now')));
    expect(server.envelope, isNotNull);
    expect(find.text(kCloudNoBackups), findsOneWidget);
    expect(find.text(kCloudNoBackupsBody), findsOneWidget);
    await tap(tester, find.byKey(const ValueKey('cloud-back-up-now')));
    await waitFor(tester, find.text('Restore'));
    expect(server.backups, hasLength(1));

    // Restore: confirm (which device, when), download, decrypt, then the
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
    expect(store.items, isEmpty, reason: 'sign-in and key erased');
  });
}
