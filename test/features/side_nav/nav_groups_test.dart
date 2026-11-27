import 'dart:ui' show Tristate;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/features/side_nav/presentation/side_nav.dart';

import '../../_support/temp_hive.dart';

void main() {
  late Box<dynamic> box;
  setUp(() async => box = await openTempSettingsBox());

  Future<GoRouter> pump(
    WidgetTester tester, {
    FeatureFlags? flags,
    String start = '/pos',
    bool reduced = false,
    Box<dynamic>? settings,
  }) async {
    await box.put(kFeaturesKey,
        (flags ?? FeatureFlags.only(Feature.values.toSet())).toStored());
    await box.put(kFeaturesIntroSeen, true);
    final container = ProviderContainer(
        overrides: [settingsBoxProvider.overrideWithValue(settings ?? box)]);
    addTearDown(container.dispose);
    final router = GoRouter(
      initialLocation: start,
      routes: [
        GoRoute(
          path: '/orders/:id',
          builder: (_, __) => const Scaffold(
            drawer: PosDrawer(),
            body: Text('page:order'),
          ),
        ),
        for (final e in kNavEntries)
          GoRoute(
            path: e.route,
            builder: (_, __) => Scaffold(
              drawer: const PosDrawer(),
              body: Text('page:${e.route}'),
            ),
          ),
      ],
    );
    addTearDown(router.dispose);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 3000);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(
        routerConfig: router,
        builder: (c, w) => MediaQuery(
            data: MediaQuery.of(c).copyWith(disableAnimations: reduced),
            child: w!),
      ),
    ));
    await tester.pumpAndSettle();
    return router;
  }

  Future<void> openDrawer(WidgetTester tester) async {
    tester.firstState<ScaffoldState>(find.byType(Scaffold).last).openDrawer();
    await tester.pumpAndSettle();
  }

  Finder header(String g) => find.byKey(ValueKey('nav-group-header-$g'));
  Finder item(String route) => find.byKey(ValueKey('nav-$route'));

  test('grouping order', () {
    final all = FeatureFlags.only(Feature.values.toSet());
    final groups = navGroups(visibleNavEntries(all));
    expect(groups.map((g) => g.$1),
        ['Sales', 'Customers', 'Catalogue', 'Money', 'Shop', 'Help']);
    expect([
      for (final g in groups) g.$2.map((e) => e.label).toList()
    ], [
      ['Orders', 'Tables', 'Close day'],
      ['Customers', 'Loyalty'],
      ['Products', 'Categories', 'Inventory'],
      ['Reports', 'Expenses', 'Tax', 'Tips'],
      ['Settings', 'Features', 'Audit Log'],
      ['Support', 'Learn', 'Shortcuts'],
    ]);
    expect(kNavEntries.first.route, '/pos');
    expect(kNavEntries.first.group, kNavPinned);
  });

  test('a group with no visible entries is dropped', () {
    final off = FeatureFlags.only(const {});
    final names = navGroups(visibleNavEntries(off)).map((g) => g.$1);
    expect(names, isNot(contains('Customers')));
    expect(names, contains('Sales')); // Orders is ungated
  });

  testWidgets('POS is pinned above the groups; all start expanded',
      (tester) async {
    await pump(tester);
    await openDrawer(tester);
    expect(item('/pos'), findsOneWidget);
    expect(tester.getTopLeft(item('/pos')).dy,
        lessThan(tester.getTopLeft(header('Sales')).dy));
    expect(item('/orders'), findsOneWidget);
    expect(item('/settings'), findsOneWidget);
  });

  testWidgets('empty group header is hidden; switched-off entries hidden',
      (tester) async {
    await pump(tester, flags: FeatureFlags.only(const {}));
    await openDrawer(tester);
    expect(header('Customers'), findsNothing);
    expect(item('/customers'), findsNothing);
    expect(item('/tables'), findsNothing);
    expect(item('/orders'), findsOneWidget);
  });

  testWidgets('tap collapses and expands; state persists across rebuild',
      (tester) async {
    await pump(tester);
    await openDrawer(tester);
    await tester.tap(header('Catalogue'));
    await tester.pumpAndSettle();
    expect(item('/products'), findsNothing);
    expect(item('/orders'), findsOneWidget);
    expect(box.get(kNavGroupsCollapsed), ['Catalogue']);

    // A fresh app over the same box keeps it collapsed.
    await pump(tester);
    await openDrawer(tester);
    expect(item('/products'), findsNothing);
    await tester.tap(header('Catalogue'));
    await tester.pumpAndSettle();
    expect(item('/products'), findsOneWidget);
    expect(box.get(kNavGroupsCollapsed), isEmpty);
  });

  testWidgets("the current route's group auto-opens", (tester) async {
    await box.put(kNavGroupsCollapsed, ['Catalogue', 'Money']);
    await pump(tester, start: '/products');
    await openDrawer(tester);
    expect(item('/products'), findsOneWidget);
    expect(item('/reports'), findsNothing); // Money stays collapsed
  });

  testWidgets('keyboard: Enter toggles a focused header', (tester) async {
    await pump(tester);
    await openDrawer(tester);
    await tester.tap(header('Money'));
    await tester.pumpAndSettle();
    expect(item('/reports'), findsNothing);
    Focus.of(tester.element(find
            .descendant(of: header('Money'), matching: find.byType(Padding))
            .first))
        .requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(item('/reports'), findsOneWidget);
  });

  testWidgets('semantics: button with expanded state, 48dp tall',
      (tester) async {
    final h = tester.ensureSemantics();
    await pump(tester);
    await openDrawer(tester);
    expect(tester.getSize(header('Sales')).height, greaterThanOrEqualTo(48));
    var data = tester.getSemantics(header('Sales'));
    expect(data.flagsCollection.isButton, isTrue);
    expect(data.flagsCollection.isExpanded, Tristate.isTrue);
    await tester.tap(header('Sales'));
    await tester.pumpAndSettle();
    data = tester.getSemantics(header('Sales'));
    expect(data.flagsCollection.isExpanded, Tristate.isFalse);
    h.dispose();
  });

  testWidgets('reduced motion: collapse is instant', (tester) async {
    await pump(tester, reduced: true);
    await openDrawer(tester);
    await tester.tap(header('Sales'));
    await tester.pump();
    expect(item('/orders'), findsNothing);
  });

  testWidgets('with motion, collapse animates', (tester) async {
    await pump(tester);
    await openDrawer(tester);
    final before =
        tester.getSize(find.byKey(const ValueKey('nav-group-Sales')));
    await tester.tap(header('Sales'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final mid = tester.getSize(find.byKey(const ValueKey('nav-group-Sales')));
    expect(mid.height, lessThan(before.height));
    expect(mid.height, greaterThan(48));
    await tester.pumpAndSettle();
  });

  Future<void> focusHeader(WidgetTester tester, String g) async {
    Focus.of(tester.element(find
            .descendant(of: header(g), matching: find.byType(Padding))
            .first))
        .requestFocus();
    await tester.pump();
  }

  testWidgets('keyboard: Space toggles a focused header', (tester) async {
    await pump(tester);
    await openDrawer(tester);
    await focusHeader(tester, 'Money');
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(item('/reports'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(item('/reports'), findsOneWidget);
  });

  testWidgets('semantics: label is the group name, hint says what a tap does',
      (tester) async {
    final h = tester.ensureSemantics();
    await pump(tester);
    await openDrawer(tester);
    var data = tester.getSemantics(header('Money'));
    expect(data.label, 'Money');
    expect(data.hint, 'Collapse');
    await tester.tap(header('Money'));
    await tester.pumpAndSettle();
    data = tester.getSemantics(header('Money'));
    expect(data.label, 'Money');
    expect(data.hint, 'Expand');
    h.dispose();
  });

  for (final bad in <Object>[
    'oops',
    7,
    {'a': 1},
    true
  ]) {
    testWidgets('a non-list stored value ($bad) falls back to all expanded',
        (tester) async {
      await box.put(kNavGroupsCollapsed, bad);
      await pump(tester);
      await openDrawer(tester);
      expect(item('/orders'), findsOneWidget);
      expect(item('/products'), findsOneWidget);
      // And a toggle still works and replaces the bad value with a list.
      await tester.tap(header('Catalogue'));
      await tester.pumpAndSettle();
      expect(item('/products'), findsNothing);
      expect(box.get(kNavGroupsCollapsed), ['Catalogue']);
    });
  }

  testWidgets('a list with odd entries is read without throwing',
      (tester) async {
    await box.put(kNavGroupsCollapsed, [5, null, 'Money']);
    await pump(tester);
    await openDrawer(tester);
    expect(item('/reports'), findsNothing);
    expect(item('/orders'), findsOneWidget);
  });

  testWidgets('a failing Hive write keeps the in-memory toggle',
      (tester) async {
    await pump(tester, settings: _FailingPutBox(box));
    await openDrawer(tester);
    await tester.tap(header('Catalogue'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(item('/products'), findsNothing);
    await tester.tap(header('Catalogue'));
    await tester.pumpAndSettle();
    expect(item('/products'), findsOneWidget);
  });

  testWidgets("auto-opening the current page's group is not saved",
      (tester) async {
    await box.put(kNavGroupsCollapsed, ['Catalogue', 'Money']);
    await pump(tester, start: '/products');
    await openDrawer(tester);
    expect(item('/products'), findsOneWidget); // shown open
    expect(box.get(kNavGroupsCollapsed), ['Catalogue', 'Money']); // unchanged
    // A user toggle saves the user's choices, not the auto-open.
    await tester.tap(header('Sales'));
    await tester.pumpAndSettle();
    expect(box.get(kNavGroupsCollapsed), ['Catalogue', 'Money', 'Sales']);
  });

  testWidgets('a sub-route (/orders/3) highlights its destination',
      (tester) async {
    final h = tester.ensureSemantics();
    await pump(tester, start: '/orders/3');
    await openDrawer(tester);
    bool selected(String route) =>
        tester.getSemantics(item(route)).flagsCollection.isSelected ==
        Tristate.isTrue;
    expect(selected('/orders'), isTrue);
    expect(selected('/pos'), isFalse);
    expect(selected('/products'), isFalse);
    h.dispose();
  });
}

/// A settings box whose writes fail.
class _FailingPutBox extends Fake implements Box<dynamic> {
  _FailingPutBox(this._inner);
  final Box<dynamic> _inner;

  @override
  dynamic get(dynamic key, {dynamic defaultValue}) =>
      _inner.get(key, defaultValue: defaultValue);

  @override
  Future<void> put(dynamic key, dynamic value) =>
      Future.error(HiveError('disk full'));
}
