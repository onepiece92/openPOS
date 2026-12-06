import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart' show SqliteException;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:path/path.dart' as p;

import 'package:pos_app/app.dart' show POSApp;
import 'package:pos_app/app_root.dart';
import 'package:pos_app/core/app_version.dart';
import 'package:pos_app/core/build_flags.dart';
import 'package:pos_app/core/providers/hive_provider.dart'
    show kWhatsNewSeenKey;
import 'package:pos_app/features/backup/data/open_failure_recovery.dart';
import 'package:pos_app/features/cloud_backup/cloud_backup_entry.dart';
import 'package:pos_app/features/cloud_backup/data/secure_store.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_providers.dart';
import 'package:pos_app/features/settings/data/factory_reset.dart';
import 'package:pos_app/features/usage/data/usage_counter.dart';

import '../../app_root_retry_test.dart' show pumpUntil;

/// Factory reset and Start fresh erase Cloud backup's sign-in, cached key
/// and pending uploads on this device.
void main() {
  late Directory docs;
  late MemorySecureStore store;
  const pathProvider = MethodChannel('plugins.flutter.io/path_provider');

  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    docs = Directory.systemTemp.createTempSync('pos_cloud_reset_');
    Hive.init(docs.path);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProvider, (_) async => docs.path);
    store = MemorySecureStore()
      ..items[CloudSecrets.session] = jsonEncode({'access_token': 'a'})
      ..items[CloudSecrets.legacyMasterKey] = base64.encode(Uint8List(32));
    debugCloudSecureStore = store;
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProvider, null);
    debugCloudSecureStore = null;
    debugCloudBuildOverride = null;
    debugCloudPlatform = null;
    await Hive.close();
    docs.deleteSync(recursive: true);
  });

  Future<File> pendingUpload() async {
    final dir = await cloudWorkDir();
    dir.createSync(recursive: true);
    return File(p.join(dir.path, 'pending.opcb'))..writeAsBytesSync([1, 2]);
  }

  Future<void> reset() async {
    final settings = await Hive.openBox<dynamic>('settings');
    await settings.put('cloud_backup_keychain_owned', true);
    await eraseLocalStores(
      settings: settings,
      heldOrders: await Hive.openBox<dynamic>('held_orders'),
      usage: await Hive.openBox<dynamic>(kUsageBoxName),
      receipts: Directory(p.join(docs.path, 'receipts')),
      temp: docs,
    );
  }

  test('cloud build on iOS: the reset erases the sign-in, key and uploads',
      () async {
    debugCloudBuildOverride = true;
    debugCloudPlatform = 'ios';
    final pending = await pendingUpload();
    final steps = <FactoryResetStep>[];
    final settings = await Hive.openBox<dynamic>('settings');
    await eraseLocalStores(
      settings: settings,
      heldOrders: await Hive.openBox<dynamic>('held_orders'),
      usage: await Hive.openBox<dynamic>(kUsageBoxName),
      receipts: Directory(p.join(docs.path, 'receipts')),
      afterStep: steps.add,
    );
    expect(store.items, isEmpty);
    expect(pending.existsSync(), isFalse);
    expect(pending.parent.existsSync(), isFalse);
    expect(steps, contains(FactoryResetStep.cloudSignInErased));
    expect(steps.indexOf(FactoryResetStep.cloudSignInErased),
        lessThan(steps.indexOf(FactoryResetStep.settingsCleared)));
  });

  test('also when the feature was switched off since (nothing is read)',
      () async {
    debugCloudBuildOverride = true;
    debugCloudPlatform = 'ios';
    await reset();
    expect(store.items, isEmpty);
    expect(store.reads, 0, reason: 'erasing reads nothing');
  });

  test(
      'a Keychain that will not clear: tried twice, then the reset goes on '
      'and the items are left orphaned for the next start to wipe', () async {
    debugCloudBuildOverride = true;
    debugCloudPlatform = 'ios';
    final stuck = _StuckStore();
    debugCloudSecureStore = stuck;
    await reset(); // no throw: the reset never loops on its error screen
    expect(stuck.attempts, 2);
    final settings = Hive.box<dynamic>('settings');
    expect(settings.get('cloud_backup_keychain_owned'), isNull,
        reason: 'not owned: the next Cloud backup start wipes them first');
  });

  test(
      'no Cloud backup on this install (offline build, or Android): the '
      'reset does not touch the Keychain at all', () async {
    for (final (build, purchases) in [(false, true), (true, false)]) {
      debugCloudBuildOverride = build;
      debugCloudPlatform = purchases ? 'ios' : 'android';
      final s = MemorySecureStore()..items['session'] = 'x';
      debugCloudSecureStore = s;
      await eraseCloudBackupLocalState();
      expect(s.items, isNotEmpty);
    }
  });

  testWidgets('Start fresh erases them too', (tester) async {
    debugCloudBuildOverride = true;
    debugCloudPlatform = 'ios';
    late File pending;
    await tester.runAsync(() async {
      final settings = await Hive.openBox<dynamic>('settings');
      await settings
          .putAll({'onboarding_complete': true, kWhatsNewSeenKey: kAppVersion});
      await Hive.openBox<dynamic>('held_orders');
      await Hive.openBox<dynamic>(kUsageBoxName);
      File(p.join(docs.path, 'pos_database.db')).writeAsStringSync('junk');
      pending = await pendingUpload();
    });
    await tester.pumpWidget(
        AppRoot(startupDbError: SqliteException(26, 'file is not a database')));
    expect(find.text(kStartFreshButton), findsOneWidget);
    final state = tester.state<AppRootState>(find.byType(AppRoot));
    await tester.runAsync(() async {
      unawaited(state.startFresh());
    });
    await pumpUntil(tester, () => find.byType(POSApp).evaluate().isNotEmpty);
    expect(find.text(kStartFreshDoneNotice), findsOneWidget);
    expect(store.items, isEmpty);
    expect(pending.existsSync(), isFalse);
    await tester.pump(const Duration(seconds: 9));
    await tester.runAsync(() async {
      await tester.pumpWidget(const SizedBox());
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
  });
}

class _StuckStore extends MemorySecureStore {
  int attempts = 0;
  @override
  Future<void> deleteAll() async {
    attempts++;
    throw StateError('locked');
  }
}
