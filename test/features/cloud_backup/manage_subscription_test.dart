import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'package:pos_app/core/build_flags.dart';
import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/features/cloud_backup/data/secure_store.dart';
import 'package:pos_app/features/cloud_backup/presentation/cloud_backup_section.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_controller.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_providers.dart';

import '../../_support/temp_hive.dart';
import '../../app_root_retry_test.dart' show pumpUntil;
import 'cloud_test_support.dart';
import 'fake_supabase.dart';

/// "Manage subscription" on the Cloud backup section: shown to every
/// signed-in user, opens Apple's subscription page in the App Store, and
/// only on a tap. When nothing opens, it says where to go instead.
void main() {
  late Box<dynamic> settings;
  late FakeSupabase server;
  late MemorySecureStore store;
  late Directory work;
  final launched = <Uri>[];
  Future<bool> Function(Uri) launcher = (_) async => true;

  final manage = find.byKey(const ValueKey('cloud-manage-subscription'));
  final failed = find.byKey(const ValueKey('cloud-manage-failed'));

  setUp(() async {
    settings = await openTempSettingsBox();
    store = MemorySecureStore();
    work = Directory.systemTemp.createTempSync('cloud_manage');
    launched.clear();
    launcher = (_) async => true;
    debugCloudBuildOverride = true;
    debugCloudPlatform = 'ios';
  });
  tearDown(() {
    debugCloudBuildOverride = null;
    debugCloudPlatform = null;
    if (work.existsSync()) work.deleteSync(recursive: true);
  });

  Future<void> pump(WidgetTester tester, String access,
      {bool signedIn = true, bool offline = false}) async {
    server = FakeSupabase(access: access)..offline = offline;
    if (signedIn) {
      store.items[CloudSecrets.session] = jsonEncode(server.serverSession());
      await settings.put(kCloudKeychainOwnedKey, true);
    }
    await settings.put(kFeaturesKey, {Feature.cloudBackup.name: true});
    tester.view.physicalSize = const Size(900, 2400);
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
        cloudSnapshotProvider.overrideWithValue(fakeSnapshot()),
        cloudInspectZipProvider.overrideWithValue(inspectBackupZip),
        cloudLinkLauncherProvider.overrideWithValue((uri) {
          launched.add(uri);
          return launcher(uri);
        }),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: ListView(children: [
            CloudBackupSection(
                restoreZip: (z, {origin, warning = false}) async {}),
          ]),
        ),
      ),
    ));
  }

  test("the link is Apple's subscription page", () {
    expect('$kCloudManageSubscriptionUri',
        'https://apps.apple.com/account/subscriptions');
  });

  for (final access in ['upload', 'read', 'none']) {
    testWidgets(
        'signed in, access $access: the row is there; nothing opens until '
        'it is tapped, then the App Store page', (tester) async {
      await pump(tester, access);
      await pumpUntil(tester, () => manage.evaluate().isNotEmpty);
      expect(find.text(kCloudManageSubscription), findsOneWidget);
      // The cancel sentences are still there.
      if (access == 'none') {
        expect(find.text(kCloudSubscribeBody), findsOneWidget);
        expect(kCloudSubscribeBody,
            contains('You can cancel at any time in the App Store.'));
      }
      await tester.pump(const Duration(seconds: 1));
      expect(launched, isEmpty, reason: 'nothing launches without a tap');

      await tester.ensureVisible(manage);
      await tester.pump();
      await tester.tap(manage);
      await tester.pump();
      expect(launched,
          [Uri.parse('https://apps.apple.com/account/subscriptions')]);
      expect(failed, findsNothing);
    });
  }

  testWidgets('the server unreachable: the row is still there', (tester) async {
    await pump(tester, 'upload', offline: true);
    await pumpUntil(
        tester, () => find.text(kCloudTryAgain).evaluate().isNotEmpty);
    expect(manage, findsOneWidget);
    expect(launched, isEmpty);
  });

  testWidgets('signed out: no row', (tester) async {
    await pump(tester, 'none', signedIn: false);
    await pumpUntil(
        tester,
        () => find
            .byKey(const ValueKey('cloud-apple-sign-in'))
            .evaluate()
            .isNotEmpty);
    expect(manage, findsNothing);
    expect(launched, isEmpty);
  });

  testWidgets('the link does not open: where to go instead', (tester) async {
    launcher = (_) async => false;
    await pump(tester, 'upload');
    await pumpUntil(tester, () => manage.evaluate().isNotEmpty);
    await tester.tap(manage);
    await tester.pump();
    await tester.pump();
    expect(
        find.text("Couldn't open the App Store. Open Settings › your name › "
            'Subscriptions.'),
        findsOneWidget);

    // A launcher that throws (no app takes the link) reads the same.
    launcher = (_) async => throw Exception('no handler');
    await tester.tap(manage);
    await tester.pump();
    await tester.pump();
    expect(failed, findsOneWidget);
    expect(tester.takeException(), isNull);

    // And it clears once the link opens.
    launcher = (_) async => true;
    await tester.tap(manage);
    await tester.pump();
    await tester.pump();
    expect(failed, findsNothing);
  });
}
