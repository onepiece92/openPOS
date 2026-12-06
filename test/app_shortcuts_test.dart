import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pos_app/app.dart' show routerProvider;
import 'package:pos_app/core/app_version.dart';
import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/features/help/presentation/shortcuts_screen.dart';

import 'features/guides/guide_app.dart';

/// The app's keyboard shortcuts.
void main() {
  final app = GuideApp();
  setUp(() async {
    await app.setUp();
    await app.settings.put(kOnboardingCompleteKey, true);
    await app.settings.put(kWhatsNewSeenKey, kAppVersion);
    await app.settings.put(kGuideOfferKey, kGuideOfferAnswered);
  });

  Future<void> meta(WidgetTester tester, LogicalKeyboardKey key,
      {bool shift = false}) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(key);
    if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await app.settle(tester);
  }

  testWidgets(
      'Cmd+S on the shortcuts screen (pushed over the sales screen) does '
      'not open it a second time', (tester) async {
    final c = await app.pump(tester);
    await meta(tester, LogicalKeyboardKey.keyS);
    expect(find.byType(ShortcutsScreen), findsOneWidget);
    await meta(tester, LogicalKeyboardKey.keyS);
    await meta(tester, LogicalKeyboardKey.slash, shift: true);
    expect(find.byType(ShortcutsScreen, skipOffstage: false), findsOneWidget);
    // One Back returns to the sales screen.
    c.read(routerProvider).pop();
    await app.settle(tester);
    expect(find.byType(ShortcutsScreen, skipOffstage: false), findsNothing);
  });
}
