import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/features/help/presentation/learn_screen.dart';

void main() {
  testWidgets('Stock tracking article says untracked products are not restocked',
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
    await tester.tap(find.text('Stock tracking'));
    await tester.pumpAndSettle();
    expect(
        find.textContaining('switched off isn\'t restocked by a void or refund'),
        findsOneWidget);
    expect(find.textContaining('corrected in Inventory'), findsOneWidget);
  });
}
