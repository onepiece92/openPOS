import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'package:pos_app/core/build_flags.dart';
import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/features/cart/presentation/providers/held_orders_notifier.dart';
import 'package:pos_app/features/cloud_backup/data/secure_store.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_controller.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_providers.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_status.dart';
import 'package:pos_app/features/features/presentation/features_screen.dart';

import '../../_support/temp_hive.dart';
import 'fake_supabase.dart';

/// Switching Cloud backup off in Features while signed in: the Features
/// screen's own "Turn off …?" confirmation says what the switch does not
/// do (cancel the subscription, delete the stored backups) and where to do
/// those. Signed out, or where Cloud backup does not exist: no message.
/// Whether someone is signed in is read from the settings box alone: no
/// request, no Keychain read, no cloud controller.
void main() {
  late Box<dynamic> settings;
  late FakeSupabase server;
  late MemorySecureStore store;

  const body = 'This stops new backups only. Your subscription continues, '
      'and your most recent stored backups are kept while it is active. To '
      'delete '
      'backups or to cancel, open Cloud backup before turning this off: '
      'each backup has Delete, and Manage subscription opens the App '
      'Store.';
  final row = find.byKey(const ValueKey('feature-cloudBackup'));
  final confirm = find.byKey(const ValueKey('feature-off-confirm'));

  setUp(() async {
    settings = await openTempSettingsBox(more: ['held_orders']);
    server = FakeSupabase();
    store = MemorySecureStore();
    debugCloudBuildOverride = true;
    debugCloudPlatform = 'ios';
    await settings.put(kFeaturesKey, {Feature.cloudBackup.name: true});
  });
  tearDown(() {
    debugCloudBuildOverride = null;
    debugCloudPlatform = null;
  });

  /// As the controller leaves it after a sign-in: the session in the
  /// Keychain and the server's last answer in the settings box.
  Future<void> signedIn([String access = 'upload']) async {
    store.items[CloudSecrets.session] = jsonEncode(server.serverSession());
    await settings.put(kCloudKeychainOwnedKey, true);
    await settings.put(kCloudAccessCacheKey, access);
  }

  Future<ProviderContainer> pump(WidgetTester tester,
      {Size size = const Size(900, 2600), double textScale = 1}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    final c = ProviderContainer(overrides: [
      settingsBoxProvider.overrideWithValue(settings),
      heldOrdersBoxProvider.overrideWithValue(Hive.box('held_orders')),
      cloudConfigProvider.overrideWithValue(kFakeConfig),
      cloudHttpClientProvider.overrideWith((_) => server.client),
      cloudSecureStoreProvider.overrideWithValue(store),
    ]);
    addTearDown(c.dispose);
    final router = GoRouter(routes: [
      GoRoute(path: '/', builder: (_, __) => const FeaturesScreen())
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
        container: c,
        child: MaterialApp.router(
            routerConfig: router,
            builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(textScale)),
                child: child!))));
    await tester.pump();
    return c;
  }

  Future<void> flip(WidgetTester tester) async {
    await tester.scrollUntilVisible(row, 300,
        scrollable: find.byType(Scrollable).first);
    await tester.pump();
    await tester.tap(find.descendant(of: row, matching: find.byType(Switch)));
    await tester.pumpAndSettle();
  }

  bool on(ProviderContainer c) =>
      c.read(featureOnProvider(Feature.cloudBackup));

  /// Nothing cloud ran to decide it.
  void expectNothingRan(int controllersBefore) {
    expect(server.count, 0, reason: 'no request');
    expect(store.reads, 0, reason: 'no Keychain read');
    expect(debugCloudControllersCreated, controllersBefore);
  }

  for (final access in ['upload', 'read', 'none']) {
    testWidgets(
        'signed in ($access): asks first, saying the subscription and the '
        'stored backups are untouched; Cancel keeps it on', (tester) async {
      await signedIn(access);
      final before = debugCloudControllersCreated;
      final c = await pump(tester);
      await flip(tester);
      expect(find.text('Turn off Cloud backup?'), findsOneWidget);
      expect(find.text(body), findsOneWidget);
      expect(on(c), isTrue, reason: 'not off until confirmed');
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(on(c), isTrue);

      await flip(tester);
      await tester.tap(confirm);
      await tester.pumpAndSettle();
      expect(on(c), isFalse);
      expect(find.text(body), findsNothing);
      // The sign-in is left as it was: switching back on finds it.
      expect(CloudStatusCache(settings).access, access);
      expectNothingRan(before);
    });
  }

  testWidgets('signed out: off at once, no message', (tester) async {
    final before = debugCloudControllersCreated;
    final c = await pump(tester);
    await flip(tester);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text(body), findsNothing);
    expect(on(c), isFalse);
    expectNothingRan(before);
  });

  testWidgets('switching it on: no message', (tester) async {
    await signedIn();
    await settings.put(kFeaturesKey, {Feature.cloudBackup.name: false});
    final c = await pump(tester);
    await flip(tester);
    expect(find.byType(AlertDialog), findsNothing);
    expect(on(c), isTrue);
  });

  testWidgets('another feature switched off while signed in: no cloud message',
      (tester) async {
    await signedIn();
    final c = await pump(tester);
    final tips = find.byKey(const ValueKey('feature-tips'));
    await tester.scrollUntilVisible(tips, 300,
        scrollable: find.byType(Scrollable).first);
    final was = c.read(featureOnProvider(Feature.tips));
    await tester.tap(find.descendant(of: tips, matching: find.byType(Switch)));
    await tester.pumpAndSettle();
    expect(find.text(body), findsNothing);
    expect(c.read(featureOnProvider(Feature.tips)), !was);
  });

  testWidgets('an offline build: no Cloud backup row, so nothing to say',
      (tester) async {
    debugCloudBuildOverride = false;
    await signedIn();
    await pump(tester);
    expect(row, findsNothing);
    expect(find.text('Cloud backup'), findsNothing);
  });

  testWidgets('fits at 320 px with 2x text', (tester) async {
    await signedIn();
    await pump(tester, size: const Size(320, 568), textScale: 2);
    await flip(tester);
    expect(find.text(body), findsOneWidget);
    expect(tester.takeException(), isNull);
    for (final e in find.byType(Text).evaluate()) {
      final box = e.renderObject! as RenderBox;
      final right = box.localToGlobal(Offset.zero).dx + box.size.width;
      expect(right, lessThanOrEqualTo(320.5),
          reason: '"${(e.widget as Text).data}" runs off the screen');
    }
    // Both buttons can be reached.
    await tester.ensureVisible(confirm);
    await tester.pump();
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text(body), findsNothing);
  });
}
