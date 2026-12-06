import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pos_app/features/guides/guide_controller.dart';
import 'package:pos_app/features/guides/guides_catalog.dart';

import '../cloud_backup/zero_network_test.dart' show CountingHttpOverrides;
import 'guide_app.dart';

/// Guides work offline, in the offline flavor too: the module imports
/// nothing of Cloud backup, no network package and no `dart:io`, and a
/// whole guide run creates no HTTP client.
void main() {
  const module = 'lib/features/guides/';
  Iterable<String> imports(File f) =>
      RegExp(r"^import\s+'([^']+)'", multiLine: true)
          .allMatches(f.readAsStringSync())
          .map((m) => m.group(1)!);

  test('the guides module imports no cloud, network or io code', () {
    final files = Directory(module)
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.dart'))
        .toList();
    expect(files, isNotEmpty);
    const allowed = [
      'package:flutter/',
      'package:flutter_riverpod/',
      'package:go_router/',
      'package:hive_flutter/',
      'package:pos_app/',
      'dart:async',
      'dart:math',
    ];
    final bad = <String>[];
    for (final f in files) {
      final src = f.readAsStringSync();
      for (final i in imports(f)) {
        if (!allowed.any(i.startsWith) ||
            i.contains('features/cloud_backup/')) {
          bad.add('${f.path}: $i');
        }
      }
      if (RegExp(r'\bHttpClient\b|\bSocket\b').hasMatch(src)) {
        bad.add('${f.path}: network class');
      }
    }
    expect(bad, isEmpty);
  });

  group('at run time', () {
    final app = GuideApp();
    late CountingHttpOverrides http;
    setUp(() async {
      await app.setUp();
      http = CountingHttpOverrides();
      HttpOverrides.global = http;
      addTearDown(() => HttpOverrides.global = null);
    });

    testWidgets('a whole guide run creates no HTTP client', (tester) async {
      await app.loadSample(tester);
      final c = await app.pump(tester);
      c.read(guideControllerProvider.notifier).start(kFirstSaleGuide);
      await app.settle(tester);
      for (final id in [
        kTargetFirstProduct,
        kTargetOpenCart,
        kTargetCheckout,
        kTargetConfirmCharge,
      ]) {
        await tester.tap(guideTarget(id).last);
        await app.settle(tester, id == kTargetConfirmCharge ? 20 : 10);
      }
      expect(find.byKey(const ValueKey('guide-done-tick')), findsOneWidget);
      await tester.pump(kGuideOutcomeDuration);
      expect(http.clients, 0);
    });
  });
}
