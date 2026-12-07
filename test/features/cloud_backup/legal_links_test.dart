import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'package:pos_app/core/build_flags.dart';
import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/features/cloud_backup/data/models.dart';
import 'package:pos_app/features/cloud_backup/data/secure_store.dart';
import 'package:pos_app/features/cloud_backup/presentation/cloud_backup_section.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_controller.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_providers.dart';

import '../../_support/temp_hive.dart';
import '../../app_root_retry_test.dart' show pumpUntil;
import 'cloud_test_support.dart';
import 'fake_supabase.dart';

/// "Terms of Use" and "Privacy Policy" beside the plans: there wherever a
/// plan can be bought, opened only on a tap, and giving the address when
/// nothing opens them.
void main() {
  test('signed-out intro: restore by signing in with Apple', () {
    expect(
        kCloudIntro,
        'Keep a copy of your backups off this device, and restore them by '
        'signing in with Apple.');
  });

  late Box<dynamic> settings;
  late FakeSupabase server;
  late MemorySecureStore store;
  late Directory work;
  final launched = <Uri>[];
  Future<bool> Function(Uri) launcher = (_) async => true;

  // Written out here on purpose: not the app's own constants.
  const termsUrl = 'https://onepiece92.github.io/openPOS/terms.html';
  const privacyUrl = 'https://onepiece92.github.io/openPOS/privacy.html';

  final terms = find.widgetWithText(TextButton, 'Terms of Use');
  final privacy = find.widgetWithText(TextButton, 'Privacy Policy');
  final failed = find.byKey(const ValueKey('cloud-legal-failed'));
  final plan = find.text(r'$0.99 / month');

  setUp(() async {
    settings = await openTempSettingsBox();
    store = MemorySecureStore();
    work = Directory.systemTemp.createTempSync('cloud_legal');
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
      {bool signedIn = true, FakeBilling Function()? billing}) async {
    server = FakeSupabase(access: access);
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
        cloudBillingFactoryProvider
            .overrideWithValue(billing ?? FakeBilling.new),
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

  Future<void> tap(WidgetTester tester, Finder link) async {
    await tester.ensureVisible(link);
    await tester.pump();
    await tester.tap(link);
    await tester.pump();
    await tester.pump();
  }

  // 'none' is the subscribe screen; 'read' is lapsed (restore only), which
  // shows the same plans.
  for (final access in ['none', 'read']) {
    testWidgets(
        'access $access: both links beside the plans; nothing opens until a '
        'tap, then exactly that page once', (tester) async {
      await pump(tester, access);
      await pumpUntil(tester, () => plan.evaluate().isNotEmpty);
      expect(terms, findsOneWidget);
      expect(privacy, findsOneWidget);
      expect(find.text(kCloudRestorePurchases), findsOneWidget);
      await tester.pump(const Duration(seconds: 1));
      expect(launched, isEmpty, reason: 'nothing launches without a tap');

      await tap(tester, terms);
      expect(launched, [Uri.parse(termsUrl)]);
      launched.clear();
      await tap(tester, privacy);
      expect(launched, [Uri.parse(privacyUrl)]);
      expect(failed, findsNothing);
    });
  }

  for (final (name, billing) in <(String, FakeBilling Function())>[
    ('the store has no plans', _NoPlans.new),
    ('the plans fail to load', _FailingPlans.new),
  ]) {
    testWidgets('$name: both links are still there', (tester) async {
      await pump(tester, 'none', billing: billing);
      await pumpUntil(
          tester, () => find.text(kCloudNoPlans).evaluate().isNotEmpty);
      expect(terms, findsOneWidget);
      expect(privacy, findsOneWidget);
      expect(launched, isEmpty);
    });
  }

  testWidgets('while the plans are loading: both links are there',
      (tester) async {
    await pump(tester, 'none', billing: _PendingPlans.new);
    await pumpUntil(tester, () => terms.evaluate().isNotEmpty);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(privacy, findsOneWidget);
    expect(launched, isEmpty);
  });

  testWidgets('a page does not open: the message gives its address',
      (tester) async {
    launcher = (_) async => false;
    await pump(tester, 'none');
    await pumpUntil(tester, () => plan.evaluate().isNotEmpty);
    expect(failed, findsNothing);

    await tap(tester, terms);
    expect(
        find.text("Couldn't open the page. Visit $termsUrl"), findsOneWidget);

    // A launcher that throws (no app takes the link) reads the same.
    launcher = (_) async => throw Exception('no handler');
    await tap(tester, privacy);
    expect(
        find.text("Couldn't open the page. Visit $privacyUrl"), findsOneWidget);
    expect(failed, findsOneWidget);
    expect(tester.takeException(), isNull);

    // And it clears once a page opens.
    launcher = (_) async => true;
    await tap(tester, privacy);
    expect(failed, findsNothing);
  });

  testWidgets('signed out: no plans, so no links', (tester) async {
    await pump(tester, 'none', signedIn: false);
    await pumpUntil(
        tester,
        () => find
            .byKey(const ValueKey('cloud-apple-sign-in'))
            .evaluate()
            .isNotEmpty);
    expect(plan, findsNothing);
    expect(terms, findsNothing);
    expect(privacy, findsNothing);
    expect(launched, isEmpty);
  });
}

class _NoPlans extends FakeBilling {
  @override
  Future<List<Plan>> loadPlans() async => const [];
}

class _FailingPlans extends FakeBilling {
  @override
  Future<List<Plan>> loadPlans() async => throw Exception('store down');
}

class _PendingPlans extends FakeBilling {
  @override
  Future<List<Plan>> loadPlans() => Completer<List<Plan>>().future;
}
