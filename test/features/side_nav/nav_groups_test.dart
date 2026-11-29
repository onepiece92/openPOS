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
    ThemeMode mode = ThemeMode.light,
  }) async {
    await box.put(kFeaturesKey,
        (flags ?? FeatureFlags.only(Feature.values.toSet())).toStored());
    await box.put(kFeaturesIntroSeen, true);
    final container = ProviderContainer(
        overrides: [settingsBoxProvider.overrideWithValue(box)]);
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
        themeMode: mode,
        theme: ThemeData.light(),
        darkTheme: ThemeData.dark(),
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

  Future<void> tapHeader(WidgetTester tester, String g) async {
    await tester.tap(header(g));
    await tester.pumpAndSettle();
  }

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

  testWidgets('empty group header is hidden; switched-off entries hidden',
      (tester) async {
    await pump(tester, flags: FeatureFlags.only(const {}));
    await openDrawer(tester);
    await tapHeader(tester, 'Sales');
    expect(header('Customers'), findsNothing);
    expect(item('/customers'), findsNothing);
    expect(item('/tables'), findsNothing);
    expect(item('/orders'), findsOneWidget);
  });

  Future<void> focusHeader(WidgetTester tester, String g) async {
    Focus.of(tester.element(find
            .descendant(of: header(g), matching: find.byType(Padding))
            .first))
        .requestFocus();
    await tester.pump();
  }

  testWidgets('every group starts collapsed; POS is pinned above them',
      (tester) async {
    await pump(tester);
    await openDrawer(tester);
    expect(item('/pos'), findsOneWidget);
    expect(tester.getTopLeft(item('/pos')).dy,
        lessThan(tester.getTopLeft(header('Sales')).dy));
    for (final r in [
      '/orders',
      '/customers',
      '/products',
      '/reports',
      '/settings',
      '/help/support'
    ]) {
      expect(item(r), findsNothing);
    }
    for (final g in [
      'Sales',
      'Customers',
      'Catalogue',
      'Money',
      'Shop',
      'Help'
    ]) {
      expect(header(g), findsOneWidget);
    }
  });

  testWidgets('collapsed again when the menu is reopened; nothing is stored',
      (tester) async {
    await box.put('nav_groups_collapsed', ['Money']); // old test build value
    await pump(tester);
    await openDrawer(tester);
    await tapHeader(tester, 'Catalogue');
    expect(item('/products'), findsOneWidget);
    tester.firstState<ScaffoldState>(find.byType(Scaffold).last).closeDrawer();
    await tester.pumpAndSettle();
    await openDrawer(tester);
    expect(item('/products'), findsNothing);
    expect(item('/reports'), findsNothing);
    expect(box.get('nav_groups_collapsed'), ['Money']); // untouched, ignored
  });

  testWidgets('accordion: opening B closes A; tapping the open one closes it',
      (tester) async {
    await pump(tester);
    await openDrawer(tester);
    await tapHeader(tester, 'Sales');
    expect(item('/orders'), findsOneWidget);
    await tapHeader(tester, 'Money');
    expect(item('/reports'), findsOneWidget);
    expect(item('/orders'), findsNothing);
    await tapHeader(tester, 'Money');
    expect(item('/reports'), findsNothing);
  });

  testWidgets('current group is marked while collapsed, not when open',
      (tester) async {
    final h = tester.ensureSemantics();
    await pump(tester, start: '/reports');
    await openDrawer(tester);
    final dot = find.byKey(const ValueKey('nav-group-current-Money'));
    expect(dot, findsOneWidget);
    expect(find.byKey(const ValueKey('nav-group-current-Sales')), findsNothing);
    expect(
        tester.getSemantics(header('Money')).label, 'Money, current section');
    expect(tester.getSemantics(header('Sales')).label, 'Sales');
    await tapHeader(tester, 'Money');
    expect(dot, findsNothing);
    expect(tester.getSemantics(header('Money')).label, 'Money');
    expect(item('/reports'), findsOneWidget);
    h.dispose();
  });

  testWidgets('keyboard: Enter and Space toggle a focused header',
      (tester) async {
    await pump(tester);
    await openDrawer(tester);
    await focusHeader(tester, 'Money');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(item('/reports'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(item('/reports'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(item('/reports'), findsOneWidget);
  });

  testWidgets('semantics: button, expanded state, hint, 48dp tall',
      (tester) async {
    final h = tester.ensureSemantics();
    await pump(tester);
    await openDrawer(tester);
    expect(tester.getSize(header('Sales')).height, greaterThanOrEqualTo(48));
    var d = tester.getSemantics(header('Sales'));
    expect(d.flagsCollection.isButton, isTrue);
    expect(d.flagsCollection.isExpanded, Tristate.isFalse);
    expect(d.hint, 'Expand');
    await tapHeader(tester, 'Sales');
    d = tester.getSemantics(header('Sales'));
    expect(d.flagsCollection.isExpanded, Tristate.isTrue);
    expect(d.hint, 'Collapse');
    h.dispose();
  });

  testWidgets('reduced motion: open is instant', (tester) async {
    await pump(tester, reduced: true);
    await openDrawer(tester);
    await tester.tap(header('Sales'));
    await tester.pump();
    expect(item('/orders'), findsOneWidget);
  });

  testWidgets('with motion, opening animates', (tester) async {
    await pump(tester);
    await openDrawer(tester);
    final g = find.byKey(const ValueKey('nav-group-Sales'));
    final before = tester.getSize(g);
    await tester.tap(header('Sales'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final mid = tester.getSize(g);
    expect(mid.height, greaterThan(before.height));
    await tester.pumpAndSettle();
    expect(tester.getSize(g).height, greaterThan(mid.height));
  });

  for (final m in [ThemeMode.light, ThemeMode.dark]) {
    testWidgets('header: app icon, "Open POS" label, subtitle ($m)',
        (tester) async {
      final h = tester.ensureSemantics();
      await pump(tester, mode: m);
      await openDrawer(tester);
      final logo = find.byKey(const ValueKey('nav-header-logo'));
      final img = find.descendant(of: logo, matching: find.byType(Image));
      expect(img, findsOneWidget);
      expect(tester.getSize(img), const Size(44, 44));
      expect(tester.takeException(), isNull);
      expect(find.text('Open POS'), findsOneWidget);
      expect(find.text('Point of Sale'), findsOneWidget);
      final d = tester.getSemantics(logo);
      expect(d.label, 'Open POS');
      expect(d.flagsCollection.isButton, isTrue);
      // Read once: the title text does not repeat the button's label.
      expect(find.bySemanticsLabel('Open POS'), findsOneWidget);
      h.dispose();
    });
  }

  testWidgets('a sub-route (/orders/3) marks its collapsed group',
      (tester) async {
    await pump(tester, start: '/orders/3');
    await openDrawer(tester);
    expect(
        find.byKey(const ValueKey('nav-group-current-Sales')), findsOneWidget);
    expect(find.byKey(const ValueKey('nav-group-current-Catalogue')),
        findsNothing);
  });

  testWidgets('closing the group that holds focus does not throw',
      (tester) async {
    await pump(tester);
    await openDrawer(tester);
    await tapHeader(tester, 'Sales');
    Focus.of(tester.element(find
            .descendant(of: item('/orders'), matching: find.byType(Row))
            .first))
        .requestFocus();
    await tester.pump();
    await tapHeader(tester, 'Money'); // Sales closes under the focus
    expect(tester.takeException(), isNull);
    expect(item('/orders'), findsNothing);
    // Focus falls back to a scope, not to nothing or the root.
    final scope = FocusManager.instance.primaryFocus;
    expect(scope, isA<FocusScopeNode>());
    expect(scope, isNot(same(FocusManager.instance.rootScope)));
  });

  testWidgets('a sub-route (/orders/3) highlights its destination',
      (tester) async {
    final h = tester.ensureSemantics();
    await pump(tester, start: '/orders/3');
    await openDrawer(tester);
    await tapHeader(tester, 'Sales');
    bool selected(String route) =>
        tester.getSemantics(item(route)).flagsCollection.isSelected ==
        Tristate.isTrue;
    expect(selected('/orders'), isTrue);
    expect(selected('/pos'), isFalse);
    await tapHeader(tester, 'Catalogue');
    expect(selected('/products'), isFalse);
    h.dispose();
  });
}
