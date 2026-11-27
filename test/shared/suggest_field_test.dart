import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:drift/drift.dart' show Value;
import 'package:hive_flutter/hive_flutter.dart';

import 'package:pos_app/core/database/app_database.dart';
import 'package:pos_app/core/providers/database_provider.dart';
import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/features/onboarding/presentation/widgets/tax_step.dart';
import 'package:pos_app/features/products/presentation/product_form_screen.dart';
import 'package:pos_app/shared/widgets/suggest_field.dart';

import '../_support/temp_hive.dart';
import '../_support/test_db.dart';

void main() {
  late TextEditingController ctrl;
  final nextNode = FocusNode();
  tearDownAll(nextNode.dispose);
  late Box<dynamic> box;
  late AppDatabase db;
  setUp(() async {
    ctrl = TextEditingController();
    box = await openTempSettingsBox();
    db = openInMemoryDatabase();
    addTearDown(db.close);
  });
  tearDown(() => ctrl.dispose());

  Future<void> pumpField(WidgetTester tester,
      {bool? chip, String suggestion = '13'}) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Column(children: [
          SuggestField(
            controller: ctrl,
            suggestion: suggestion,
            showUseChip: chip ?? false,
            decoration: const InputDecoration(labelText: 'Rate'),
          ),
          TextField(focusNode: nextNode),
        ]),
      ),
    ));
  }

  Future<void> focusField(WidgetTester tester) async {
    await tester.tap(find.byType(TextFormField));
    await tester.pump();
  }

  bool nextFocused(WidgetTester tester) => nextNode.hasFocus;

  testWidgets('shows the suggestion as grey placeholder text', (tester) async {
    await pumpField(tester);
    expect(find.text('13'), findsOneWidget);
    expect(ctrl.text, '');
  });

  testWidgets('Tab fills an empty focused field', (tester) async {
    await pumpField(tester);
    await focusField(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(ctrl.text, '13');
    expect(nextFocused(tester), isFalse);
  });

  testWidgets('Tab on a typed field moves focus and does not change it',
      (tester) async {
    await pumpField(tester);
    await focusField(tester);
    await tester.enterText(find.byType(TextFormField), '5');
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(ctrl.text, '5');
    expect(nextFocused(tester), isTrue);
  });

  testWidgets('Shift+Tab never fills', (tester) async {
    await pumpField(tester);
    await focusField(tester);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();
    expect(ctrl.text, '');
  });

  testWidgets('a field the user filled then cleared is not filled by Tab',
      (tester) async {
    await pumpField(tester);
    await focusField(tester);
    await tester.enterText(find.byType(TextFormField), '7');
    await tester.enterText(find.byType(TextFormField), '');
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(ctrl.text, '');
    expect(nextFocused(tester), isTrue);
  });

  testWidgets('a pre-filled field that is then cleared is not filled by Tab',
      (tester) async {
    ctrl.text = '10';
    await pumpField(tester);
    await focusField(tester);
    ctrl.clear();
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(ctrl.text, '');
  });

  testWidgets('no suggestion: Tab just moves on', (tester) async {
    await pumpField(tester, suggestion: '');
    await focusField(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(ctrl.text, '');
    expect(nextFocused(tester), isTrue);
  });

  testWidgets('the Use chip fills on touch, then disappears', (tester) async {
    await pumpField(tester, chip: true);
    expect(find.text('Use'), findsOneWidget);
    await tester.tap(find.text('Use'));
    await tester.pump();
    expect(ctrl.text, '13');
    expect(find.text('Use'), findsNothing);
  });

  testWidgets('no chip when the platform has a keyboard', (tester) async {
    await pumpField(tester, chip: false);
    expect(find.text('Use'), findsNothing);
  });

  testWidgets('semantics: suggestion announced once as a hint; chip labelled',
      (tester) async {
    final h = tester.ensureSemantics();
    await pumpField(tester, chip: true);
    final node = tester.getSemantics(find.byType(TextFormField));
    expect('Suggested: 13'.allMatches(node.hint).length, 1);
    expect(node.hint.contains('\n13'), isFalse);
    expect(find.bySemanticsLabel('Use suggested value 13'), findsOneWidget);
    h.dispose();
  });

  testWidgets('chip toggling keeps the field State, error text and focus',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final key = GlobalKey<FormState>();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Form(
          key: key,
          child: SuggestField(
            controller: ctrl,
            suggestion: '13',
            validator: (v) => (v ?? '').length < 2 ? 'too short' : null,
          ),
        ),
      ),
    ));
    expect(find.text('Use'), findsOneWidget);
    final before = tester.state(find.byType(TextField));
    key.currentState!.validate();
    await tester.pump();
    expect(find.text('too short'), findsOneWidget);
    await tester.enterText(find.byType(TextFormField), 'a');
    await tester.pump();
    expect(find.text('Use'), findsNothing); // chip hid
    expect(identical(tester.state(find.byType(TextField)), before), isTrue);
    expect(find.text('too short'), findsOneWidget);
    // and back again
    await tester.enterText(find.byType(TextFormField), '');
    await tester.pump();
    expect(identical(tester.state(find.byType(TextField)), before), isTrue);
    debugDefaultTargetPlatformOverride = null;
  });

  group('applied fields', () {
    testWidgets('onboarding tax name and rate show the country defaults',
        (tester) async {
      final name = TextEditingController();
      final rate = TextEditingController();
      addTearDown(name.dispose);
      addTearDown(rate.dispose);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: TaxStep(
            nameController: name,
            rateController: rate,
            currencySymbol: 'Rs',
            suggestedName: 'VAT',
            suggestedRate: '13',
          ),
        ),
      ));
      final fields = find.byType(SuggestField);
      expect(fields, findsNWidgets(2));
      expect(tester.widget<SuggestField>(fields.at(0)).suggestion, 'VAT');
      expect(tester.widget<SuggestField>(fields.at(1)).suggestion, '13');
      expect(find.text('VAT'), findsOneWidget);
      expect(find.text('13'), findsOneWidget);
    });

    testWidgets('product form main unit suggests pcs and Tab fills it',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1000, 2400);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(ProviderScope(
        overrides: [
          settingsBoxProvider.overrideWithValue(box),
          databaseProvider.overrideWithValue(db),
        ],
        child: const MaterialApp(home: ProductFormScreen()),
      ));
      await tester.pump();
      final f = find
          .byWidgetPredicate((w) => w is SuggestField && w.suggestion == 'pcs');
      expect(f, findsOneWidget);
      final c = tester.widget<SuggestField>(f).controller;
      expect(c.text, '');
      await tester
          .tap(find.descendant(of: f, matching: find.byType(TextFormField)));
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(c.text, 'pcs');
      await tester.pumpWidget(const SizedBox());
      await tester.pump(Duration.zero);
    });

    Future<GoRouter> pumpForm(WidgetTester tester, {int? productId}) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1000, 3000);
      addTearDown(tester.view.reset);
      final router = GoRouter(routes: [
        GoRoute(path: '/', builder: (_, __) => const Scaffold()),
        GoRoute(
            path: '/form',
            builder: (_, __) => ProductFormScreen(productId: productId)),
      ]);
      addTearDown(router.dispose);
      await tester.pumpWidget(ProviderScope(
        overrides: [
          settingsBoxProvider.overrideWithValue(box),
          databaseProvider.overrideWithValue(db),
        ],
        child: MaterialApp.router(routerConfig: router),
      ));
      unawaited(router.push('/form'));
      await tester.pump();
      await tester.pump();
      return router;
    }

    Future<void> tapSave(WidgetTester tester, String label) async {
      final btn = find.text(label);
      await tester.ensureVisible(btn);
      await tester.tap(btn);
      await tester
          .runAsync(() => Future.delayed(const Duration(milliseconds: 300)));
      await tester.pump();
      await tester.pump();
    }

    testWidgets('saving a new product with an empty unit stores pcs',
        (tester) async {
      await pumpForm(tester);
      await tester.enterText(
          find.widgetWithText(TextFormField, 'Product name *'), 'Tea');
      await tester.enterText(
          find.widgetWithText(TextFormField, 'Selling price *'), '5');
      await tapSave(tester, 'Add Product');
      final rows = await tester.runAsync(() => db.productsDao.watchAll().first);
      expect(rows!.single.name, 'Tea');
      expect(rows.single.unit, 'pcs');
      await tester.pumpWidget(const SizedBox());
      await tester.pump(Duration.zero);
    });

    testWidgets('edit: unit loads, Tab moves on, emptied unit saves as pcs',
        (tester) async {
      final id = (await tester.runAsync(() => db.productsDao.upsert(
          ProductsCompanion.insert(
              name: 'Rice', sku: 'R1', price: 3, unit: const Value('kg')))))!;
      await pumpForm(tester, productId: id);
      await tester
          .runAsync(() => Future.delayed(const Duration(milliseconds: 300)));
      await tester.pump();
      final unitField = find.widgetWithText(TextFormField, 'Main unit');
      expect(tester.widget<TextFormField>(unitField).controller!.text, 'kg');
      await tester.tap(unitField);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(tester.widget<TextFormField>(unitField).controller!.text, 'kg');
      expect(FocusManager.instance.primaryFocus?.hasFocus, isTrue);
      // user clears it: Tab must not fill, and save falls back to pcs
      await tester.enterText(unitField, '');
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(tester.widget<TextFormField>(unitField).controller!.text, '');
      await tapSave(tester, 'Save Changes');
      final p = await tester.runAsync(() => db.productsDao.getById(id));
      expect(p!.unit, 'pcs');
      await tester.pumpWidget(const SizedBox());
      await tester.pump(Duration.zero);
    });

    testWidgets('onboarding: untouched pre-filled values stay as they were',
        (tester) async {
      final name = TextEditingController(text: 'GST');
      final rate = TextEditingController(text: '18');
      addTearDown(name.dispose);
      addTearDown(rate.dispose);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: TaxStep(
            nameController: name,
            rateController: rate,
            currencySymbol: 'Rs',
            suggestedName: 'VAT',
            suggestedRate: '13',
          ),
        ),
      ));
      await tester.tap(find.byType(TextFormField).first);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(name.text, 'GST');
      expect(rate.text, '18');
      expect(find.text('Use'), findsNothing);
    });
  });
}
