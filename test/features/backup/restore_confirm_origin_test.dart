import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pos_app/features/backup/data/snapshot_providers.dart';
import 'package:pos_app/features/backup/data/snapshot_service.dart';
import 'package:pos_app/features/backup/presentation/backup_screen.dart';

import '../../app_root_retry_test.dart' show pumpUntil;

/// The app's one restore confirmation, as a cloud restore uses it: the
/// date and device sealed inside the backup are shown once, in place of the
/// zip's own date, and a warning makes Cancel the default.
void main() {
  late Directory tmp;
  late File zip;
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('restore_origin');
    zip = File('${tmp.path}/b.zip')..writeAsBytesSync(List.filled(2048, 1));
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  Future<void> open(WidgetTester tester,
      {String? origin, bool warning = false}) async {
    await tester.pumpWidget(ProviderScope(
      overrides: [
        snapshotCoordinatorProvider.overrideWith((ref) => _Inspecting(ref)),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: Consumer(
            builder: (context, ref, _) => TextButton(
              onPressed: () => confirmAndRestoreBackup(context, ref, zip,
                  origin: origin, warning: warning),
              child: const Text('go'),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('go'));
    // The confirmation reads the zip's size (real file IO) first.
    await pumpUntil(
        tester,
        () => find
            .byKey(const ValueKey('restore-confirm-text'))
            .evaluate()
            .isNotEmpty);
    await tester.pumpAndSettle();
  }

  String text(WidgetTester tester) => tester
      .widget<Text>(find.byKey(const ValueKey('restore-confirm-text')))
      .data!;

  testWidgets('without an origin: the zip\'s own date, as before',
      (tester) async {
    await open(tester);
    expect(find.text('Restore this backup?'), findsOneWidget);
    expect(text(tester), startsWith('Backup from '));
    expect(
        tester
            .widget<TextButton>(
                find.byKey(const ValueKey('restore-confirm-cancel')))
            .autofocus,
        isFalse);
  });

  testWidgets('a cloud origin replaces the date: shown once', (tester) async {
    const origin = 'This backup was made on Nov 20, 2026 10:00 AM on Till 2.';
    await open(tester, origin: origin);
    expect(find.text('Restore this backup?'), findsOneWidget);
    final t = text(tester);
    expect(t, startsWith('$origin\n\nSize: 2 KB'));
    expect(t, isNot(contains('Backup from')),
        reason: 'one date, the sealed one');
    expect('made on'.allMatches(t), hasLength(1));
  });

  testWidgets(
      'a warning: its own title, Cancel is the default and restores '
      'nothing', (tester) async {
    const origin = 'This backup was made on Nov 17, 2026 10:00 AM on Till 2, '
        'not Nov 20, 2026 10:00 AM as shown in the list. Restore it anyway?';
    await open(tester, origin: origin, warning: true);
    expect(find.text('Not the date in the list'), findsOneWidget);
    expect(text(tester), startsWith(origin));
    expect(
        tester
            .widget<TextButton>(
                find.byKey(const ValueKey('restore-confirm-cancel')))
            .autofocus,
        isTrue);
    await tester.tap(find.byKey(const ValueKey('restore-confirm-cancel')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('restore-confirm-text')), findsNothing);
    expect(zip.existsSync(), isTrue, reason: 'nothing restored or consumed');
  });
}

class _Inspecting extends SnapshotCoordinator {
  _Inspecting(super.ref);

  @override
  Future<SnapshotManifest> inspect(File zip) async => SnapshotManifest(
        formatVersion: 2,
        schemaVersion: 16,
        createdAt: DateTime(2026, 11, 20, 9, 58),
        dbBytes: 100,
        hiveBoxes: const ['settings'],
      );
}
