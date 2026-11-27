import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/core/theme/app_theme.dart';
import 'package:pos_app/core/theme/tron_border.dart';
import 'package:pos_app/features/cart/domain/cart_item.dart';
import 'package:pos_app/features/cart/presentation/providers/held_orders_notifier.dart';
import 'package:pos_app/features/cart/presentation/widgets/held_tickets_bar.dart';

double _lum(Color c) {
  double f(double v) =>
      v <= 0.03928 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4).toDouble();
  return 0.2126 * f(c.r) + 0.7152 * f(c.g) + 0.0722 * f(c.b);
}

double _contrast(Color a, Color b) {
  final hi = _lum(a) > _lum(b) ? a : b;
  final lo = identical(hi, a) ? b : a;
  return (_lum(hi) + 0.05) / (_lum(lo) + 0.05);
}

void main() {
  test('cyan constants: #00E5FF dark, a darker cyan that passes 3:1 in light',
      () {
    expect(kTronCyanDark, const Color(0xFF00E5FF));
    expect(const TronBorderPainter(0).color, kTronCyanDark);
    expect(tronCyanFor(Brightness.dark), kTronCyanDark);
    expect(tronCyanFor(Brightness.light), kTronCyanLight);
    // #00E5FF would fail on light surfaces; the light one clears 3:1 on the
    // page colour and the darkest light surface.
    expect(_contrast(kTronCyanDark, const Color(0xFFF5F5F8)), lessThan(3));
    expect(_contrast(kTronCyanLight, const Color(0xFFF5F5F8)),
        greaterThanOrEqualTo(3));
    expect(_contrast(kTronCyanLight, const Color(0xFFDCDDE4)),
        greaterThanOrEqualTo(3));
    // Dark surface is fine for #00E5FF.
    expect(_contrast(kTronCyanDark, const Color(0xFF32333B)),
        greaterThanOrEqualTo(3));
  });

  group('held-tickets bar border', () {
    late Directory tmp;
    late Box<dynamic> heldBox;
    late Box<dynamic> settingsBox;
    late ProviderContainer c;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('pos_cyan_');
      Hive.init(tmp.path);
      heldBox = await Hive.openBox<dynamic>('held_orders', bytes: Uint8List(0));
      settingsBox =
          await Hive.openBox<dynamic>('settings', bytes: Uint8List(0));
      c = ProviderContainer(overrides: [
        settingsBoxProvider.overrideWithValue(settingsBox),
        heldOrdersBoxProvider.overrideWithValue(heldBox),
      ]);
      c.read(heldOrdersProvider.notifier).hold(
        [
          CartItem(
              productId: 1,
              name: 'Item',
              unitPrice: 10,
              quantity: 1,
              isTaxable: false),
        ],
        ticketNumber: 'T-0001',
      );
    });

    tearDown(() async {
      c.dispose();
      await Hive.close();
      await tmp.delete(recursive: true);
    });

    Future<TronBorderPainter> pumpBar(
      WidgetTester tester, {
      required ThemeMode mode,
      bool reduceMotion = false,
    }) async {
      await tester.pumpWidget(UncontrolledProviderScope(
        container: c,
        child: MediaQuery(
          data: MediaQueryData(disableAnimations: reduceMotion),
          child: MaterialApp(
            theme: AppTheme.light(),
            darkTheme: AppTheme.dark(),
            themeMode: mode,
            home: const Scaffold(bottomNavigationBar: HeldTicketsBar()),
          ),
        ),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      final border = find.byWidgetPredicate(
          (w) => w is CustomPaint && w.painter is TronBorderPainter);
      return tester.widget<CustomPaint>(border).painter! as TronBorderPainter;
    }

    testWidgets('dark mode: #00E5FF, animated', (tester) async {
      final p = await pumpBar(tester, mode: ThemeMode.dark);
      expect(p.color, const Color(0xFF00E5FF));
      expect(p.staticBorder, isFalse);
      expect(tester.binding.hasScheduledFrame, isTrue);
    });

    testWidgets('light mode: the darker cyan', (tester) async {
      final p = await pumpBar(tester, mode: ThemeMode.light);
      expect(p.color, kTronCyanLight);
      expect(p.staticBorder, isFalse);
    });

    testWidgets('reduced motion: static border, no frames scheduled',
        (tester) async {
      final p = await pumpBar(tester, mode: ThemeMode.dark, reduceMotion: true);
      expect(p.staticBorder, isTrue);
      expect(p.color, const Color(0xFF00E5FF));
      expect(p.t, 0);
      await tester.pump(const Duration(seconds: 3));
      expect(tester.binding.hasScheduledFrame, isFalse);
      expect(tester.binding.transientCallbackCount, 0);
    });
  });
}
