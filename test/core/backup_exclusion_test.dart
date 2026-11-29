import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pos_app/core/platform/backup_exclusion.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test/backup_exclusion');
  late Directory docs;
  late List<MethodCall> calls;

  setUp(() async {
    docs = await Directory.systemTemp.createTemp('pos_docs_');
    calls = [];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return 3;
    });
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    await docs.delete(recursive: true);
  });

  test('the channel name matches the Swift side', () {
    expect(kBackupExclusionChannel.name, 'com.openpos/backup_exclusion');
  });

  test('iOS: called once with the db, -wal, -shm, boxes, receipts, backups',
      () async {
    await excludeAppDataFromBackup(
        isIOS: true, channel: channel, documents: docs);
    expect(calls, hasLength(1));
    expect(calls.single.method, 'exclude');
    final paths =
        ((calls.single.arguments as Map)['paths'] as List).cast<String>();
    String d(String f) => '${docs.path}/$f';
    expect(
        paths,
        containsAll([
          d('pos_database.db'),
          d('pos_database.db-wal'),
          d('pos_database.db-shm'),
          d('settings.hive'),
          d('held_orders.hive'),
          d('usage.hive'),
          d('settings.lock'),
          d('receipts'),
          d('backups'),
        ]));
    expect(paths.every((p) => p.startsWith(docs.path)), isTrue);
  });

  test('not iOS (Android, macOS, others): the channel is never called',
      () async {
    await excludeAppDataFromBackup(
        isIOS: false, channel: channel, documents: docs);
    expect(calls, isEmpty);
  });

  test('default on the test host (not iOS): never called', () async {
    await excludeAppDataFromBackup(channel: channel, documents: docs);
    expect(calls, isEmpty);
  });

  test('a failing channel never throws', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            channel, (call) async => throw PlatformException(code: 'x'));
    await excludeAppDataFromBackup(
        isIOS: true, channel: channel, documents: docs);
    // And a missing handler (no native side) is swallowed too.
    await excludeAppDataFromBackup(
        isIOS: true,
        channel: const MethodChannel('test/nothing_registered'),
        documents: docs);
  });
}
