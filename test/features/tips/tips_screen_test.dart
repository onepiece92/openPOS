import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/features/tips/tips_screen.dart';
import 'package:pos_app/features/tips/tips_settings.dart';

void main() {
  late Directory tmp;
  late Box<dynamic> box;
  late ProviderContainer c;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('pos_tipscreen_');
    Hive.init(tmp.path);
    box = await Hive.openBox<dynamic>('settings', bytes: Uint8List(0));
    c = ProviderContainer(
        overrides: [settingsBoxProvider.overrideWithValue(box)]);
  });

  tearDown(() async {
    c.dispose();
    await Hive.close();
    await tmp.delete(recursive: true);
  });

  Future<void> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(900, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(UncontrolledProviderScope(
        container: c,
        child: const MaterialApp(
            home: Scaffold(body: SingleChildScrollView(
                child: Column(children: [TipPresetsEditor(), TipPreview()]))))));
  }

  Finder previewChip(String t) => find.descendant(
      of: find.byKey(const ValueKey('tip-preview')), matching: find.text(t));

  testWidgets('one row per percentage; the preview matches', (tester) async {
    await pump(tester);
    for (final t in ['15%', '18%', '20%']) {
      expect(find.text(t), findsNWidgets(2)); // row + preview chip
    }
    expect(previewChip('No tip'), findsOneWidget);
    expect(previewChip('Custom'), findsOneWidget);
  });

  testWidgets('add, edit and remove save at once', (tester) async {
    await pump(tester);
    await tester.tap(find.byKey(const ValueKey('tip-add')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '25');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(c.read(tipsSettingsProvider).presets, [15, 18, 20, 25]);
    expect(box.get(kTipPresets), [15.0, 18.0, 20.0, 25.0]);
    expect(previewChip('25%'), findsOneWidget);

    // Edit 18 -> 12.5.
    await tester.tap(find.widgetWithText(ListTile, '18%'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '12.5');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(c.read(tipsSettingsProvider).presets, [15, 12.5, 20, 25]);

    // Remove the first row.
    await tester.tap(find.byKey(const ValueKey('tip-remove-0')));
    await tester.pumpAndSettle();
    expect(c.read(tipsSettingsProvider).presets, [12.5, 20, 25]);
    expect(previewChip('15%'), findsNothing);
  });

  testWidgets('swipe removes a row', (tester) async {
    await pump(tester);
    await tester.drag(
        find.widgetWithText(ListTile, '18%'), const Offset(-800, 0));
    await tester.pumpAndSettle();
    expect(c.read(tipsSettingsProvider).presets, [15, 20]);
  });

  testWidgets('limit: add is off at 4; the last one cannot be removed',
      (tester) async {
    await box.put(kTipPresets, [10.0, 15.0, 20.0, 25.0]);
    c.invalidate(tipsSettingsProvider);
    await pump(tester);
    expect(
        tester
            .widget<IconButton>(find.byKey(const ValueKey('tip-add')))
            .onPressed,
        isNull);
    for (var i = 0; i < 3; i++) {
      await tester.tap(find.byKey(const ValueKey('tip-remove-0')));
      await tester.pumpAndSettle();
    }
    expect(c.read(tipsSettingsProvider).presets, [25]);
    expect(
        tester
            .widget<IconButton>(find.byKey(const ValueKey('tip-remove-0')))
            .onPressed,
        isNull);
  });

  testWidgets('values must be above 0, at most 100, and not repeated',
      (tester) async {
    await pump(tester);
    Future<void> tryAdd(String v) async {
      await tester.tap(find.byKey(const ValueKey('tip-add')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), v);
      await tester.tap(find.text('Save'));
      await tester.pump();
    }

    await tryAdd('0');
    expect(find.text('Must be above 0 and at most 100'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '101');
    await tester.tap(find.text('Save'));
    await tester.pump();
    expect(find.text('Must be above 0 and at most 100'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'abc');
    await tester.tap(find.text('Save'));
    await tester.pump();
    expect(find.text('Enter a number'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '18');
    await tester.tap(find.text('Save'));
    await tester.pump();
    expect(find.textContaining('already in the list'), findsOneWidget);
    expect(c.read(tipsSettingsProvider).presets, [15, 18, 20]);
    // 100 is allowed.
    await tester.enterText(find.byType(TextField), '100');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(c.read(tipsSettingsProvider).presets, [15, 18, 20, 100]);
  });

  testWidgets('the tip base switch saves', (tester) async {
    tester.view.physicalSize = const Size(900, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(UncontrolledProviderScope(
        container: c, child: const MaterialApp(home: TipsScreen())));
    await tester.tap(find.text('Tip on total after tax'));
    await tester.pump();
    expect(c.read(tipsSettingsProvider).postTax, isTrue);
  });
}
