import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/features/help/presentation/learn_screen.dart';

void main() {
  testWidgets('Closing the day article names its Features switch',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(900, 3000);
    addTearDown(tester.view.reset);
    // Guides off: the articles alone.
    await tester.pumpWidget(ProviderScope(
      overrides: [
        featureFlagsProvider.overrideWithValue(FeatureFlags.only(const {})),
      ],
      child: const MaterialApp(home: LearnScreen()),
    ));
    await tester.tap(find.text('Closing the day'));
    await tester.pumpAndSettle();
    expect(
        find.textContaining('(turn on ${Feature.endOfDay.label} in Features)'),
        findsOneWidget);
    expect(find.textContaining('"Not counted"'), findsOneWidget);
  });
}
