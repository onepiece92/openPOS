import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/features/loyalty/loyalty_screen.dart';

import '../../_support/temp_hive.dart';

void main() {
  late Box<dynamic> box;
  setUp(() async => box = await openTempSettingsBox());

  testWidgets('loyalty rates still save from the Loyalty screen',
      (tester) async {
    final c = ProviderContainer(
        overrides: [settingsBoxProvider.overrideWithValue(box)]);
    addTearDown(c.dispose);
    tester.view.physicalSize = const Size(900, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(UncontrolledProviderScope(
        container: c, child: const MaterialApp(home: LoyaltyScreen())));

    await tester.tap(find.text('Earn Rate'));
    await tester.pumpAndSettle();
    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), '2');
    await tester.enterText(fields.at(1), '0.5');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(c.read(loyaltyEarnRateProvider), 2);
    expect(c.read(loyaltyPointValueProvider), 0.5);
    expect(box.get(kLoyaltyEarnRate), 2.0);
    expect(box.get(kLoyaltyPointValue), 0.5);
    expect(find.text('2 pt per 1 currency unit spent'), findsOneWidget);
  });
}
