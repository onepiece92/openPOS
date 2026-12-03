import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'package:pos_app/core/build_flags.dart';
import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/features/cloud_backup/crypto/envelope.dart';
import 'package:pos_app/features/cloud_backup/crypto/kdf.dart';
import 'package:pos_app/features/cloud_backup/data/secure_store.dart';
import 'package:pos_app/features/cloud_backup/presentation/cloud_backup_section.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_providers.dart';
import 'package:pos_app/shared/widgets/app_empty_state.dart';

import '../../_support/temp_hive.dart';
import '../../app_root_retry_test.dart' show pumpUntil;
import 'fake_supabase.dart';

/// Cloud backups list with nothing in it: one sentence, and a Back up now
/// button only for someone signed in, unlocked, allowed to upload, and not
/// on the sample shop.
void main() {
  late Box<dynamic> settings;
  late Directory work;

  setUp(() async {
    settings = await openTempSettingsBox();
    work = Directory.systemTemp.createTempSync('cloud_empty');
    debugCloudBuildOverride = true;
    debugCloudPlatform = 'ios';
  });
  tearDown(() {
    debugCloudBuildOverride = null;
    debugCloudPlatform = null;
    if (work.existsSync()) work.deleteSync(recursive: true);
  });

  /// Signed in and unlocked on a server with no backups.
  Future<FakeSupabase> pump(WidgetTester tester,
      {required String access, bool sample = false}) async {
    final server = FakeSupabase(access: access);
    final store = MemorySecureStore();
    await tester.runAsync(() async {
      final k = await const KeyManager(newParams: KdfParams.testing)
          .createKeys('a good passphrase');
      server.envelope = {'user_id': kFakeUserId, ...k.envelope.toJson()};
      store.items[CloudSecrets.session] = jsonEncode(server.serverSession());
      store.items[CloudSecrets.masterKey] = await cachedKeyEntry(k.masterKey);
    });
    await settings.put('cloud_backup_keychain_owned', true);
    if (sample) await settings.put(kSampleShopKey, 'US');
    addTearDown(() => settings.delete(kSampleShopKey));
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        settingsBoxProvider.overrideWithValue(settings),
        cloudConfigProvider.overrideWithValue(kFakeConfig),
        cloudHttpClientProvider.overrideWith((_) => server.client),
        cloudSecureStoreProvider.overrideWithValue(store),
        cloudWorkDirProvider.overrideWithValue(() async => work),
        cloudBillingFactoryProvider.overrideWithValue(FakeBilling.new),
        cloudKeyManagerProvider
            .overrideWithValue(const KeyManager(newParams: KdfParams.testing)),
        cloudSnapshotProvider.overrideWithValue((dir) async =>
            File('${dir.path}/snap.zip')..writeAsBytesSync(Uint8List(5000))),
      ],
      child: MaterialApp(
        builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: child!),
        home: Scaffold(
            body: SingleChildScrollView(
                child: CloudBackupSection(
                    restoreZip: (z, {origin, warning = false}) async {}))),
      ),
    ));
    await pumpUntil(
        tester, () => find.text(kCloudNoBackups).evaluate().isNotEmpty);
    return server;
  }

  final backUp = find.byKey(const ValueKey('cloud-back-up-now'));

  testWidgets('signed in, unlocked, may upload: the sentence and one button',
      (tester) async {
    final server = await pump(tester, access: 'upload');
    expect(find.text(kCloudNoBackupsBody), findsOneWidget);
    expect(backUp, findsOneWidget, reason: 'one Back up now, not two');
    expect(find.descendant(of: find.byType(AppEmptyState), matching: backUp),
        findsOneWidget);
    expect(find.text(kCloudBackUpNow), findsOneWidget);
    expect(tester.getSize(backUp).height, greaterThanOrEqualTo(44));
    expect(tester.takeException(), isNull, reason: 'small phone, 2x text');
    await tester.ensureVisible(backUp);
    await tester.tap(backUp);
    await pumpUntil(tester, () => server.backups.length == 1);
  });

  testWidgets('read-only window: the sentence, no button of its own',
      (tester) async {
    await pump(tester, access: 'read');
    expect(find.text(kCloudNoBackupsBody), findsOneWidget);
    expect(find.descendant(of: find.byType(AppEmptyState), matching: backUp),
        findsNothing);
    expect(find.byType(FilledButton), findsOneWidget,
        reason: 'only the existing, disabled Back up now');
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull);
  });

  testWidgets('sample shop: no first-backup button, nothing uploaded',
      (tester) async {
    final server = await pump(tester, access: 'upload', sample: true);
    expect(find.text(kCloudNoBackupsBody), findsOneWidget);
    expect(find.descendant(of: find.byType(AppEmptyState), matching: backUp),
        findsNothing);
    expect(server.backups, isEmpty);
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull,
        reason: 'the top Back up now is disabled on the sample shop');
  });
}
