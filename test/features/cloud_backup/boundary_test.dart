import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The cloud module stays behind its one guarded entry point, so the
/// offline build can drop it (see lib/core/build_flags.dart).
void main() {
  const module = 'lib/features/cloud_backup/';
  const entry = '${module}cloud_backup_entry.dart';
  final dartFiles = Directory('lib')
      .listSync(recursive: true)
      .whereType<File>()
      .where((f) => f.path.endsWith('.dart'))
      .toList();
  Iterable<String> imports(File f) =>
      RegExp(r"^import\s+'([^']+)'", multiLine: true)
          .allMatches(f.readAsStringSync())
          .map((m) => m.group(1)!);

  test('outside the module, only the entry point is imported', () {
    final bad = <String>[];
    for (final f in dartFiles) {
      if (f.path.startsWith(module)) continue;
      for (final i in imports(f)) {
        if (i.contains('features/cloud_backup/') &&
            i !=
                'package:pos_app/features/cloud_backup/cloud_backup_entry.dart') {
          bad.add('${f.path}: $i');
        }
      }
    }
    expect(bad, isEmpty);
  });

  test('network, hash and store packages are imported only in the module', () {
    const cloudOnly = [
      'package:http/',
      'package:crypto/',
      'package:in_app_purchase',
      'package:supabase',
      'package:sign_in_with_apple',
    ];
    final bad = <String>[];
    for (final f in dartFiles) {
      if (f.path.startsWith(module)) continue;
      for (final i in imports(f)) {
        if (cloudOnly.any(i.startsWith)) bad.add('${f.path}: $i');
      }
    }
    expect(bad, isEmpty);
    for (final f in dartFiles) {
      if (f.path.startsWith(module)) continue;
      expect(RegExp(r'\bHttpClient\(').hasMatch(f.readAsStringSync()), isFalse,
          reason: '${f.path} must not open its own HttpClient');
    }
  });

  test('every public function of the entry point starts with the guard', () {
    final src = File(entry).readAsStringSync();
    final fns = RegExp(
            r'^(?:Widget\??|String\?|Future<void>|List<RouteBase>|void|Map<String, Object\?>\?) (\w+)\(',
            multiLine: true)
        .allMatches(src)
        .toList();
    expect(fns.map((m) => m.group(1)), [
      'cloudBackupNavFooter',
      'cloudBackupRoutes',
      'cloudBackupStatusButton',
      'cloudBackupHost',
      'cloudBackupAfterCloseDay',
      'cloudBackupSection',
      'cloudBackupSettingsRow',
      'cloudBackupResetNote',
      'cloudBackupTurnOffNote',
      'eraseCloudBackupLocalState',
      'cloudBackupKeysBeforeRestore',
      'cloudBackupKeysAfterRestore',
      'cloudBackupStopUpload',
    ]);
    for (final m in fns) {
      final open =
          RegExp(r'\)(?: async)? \{\n').firstMatch(src.substring(m.end))!;
      final body = src.substring(m.end + open.end).trimLeft();
      expect(
          body.startsWith(
                  'if (kCloudCodeCompiledOut || !cloudBackupAvailable)') ||
              body.startsWith('if (kCloudCodeCompiledOut || !isCloudBuild)'),
          isTrue,
          reason: '${m.group(1)} must check the compile-time guard first');
    }
  });

  test('supabase_flutter is not a dependency', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    bool dep(String name) =>
        RegExp('^\\s+$name:', multiLine: true).hasMatch(pubspec);
    expect(dep('supabase_flutter'), isFalse);
    // Backups are not encrypted by the app: the encryption packages of
    // the earlier design must not come back unnoticed.
    expect(dep('cryptography'), isFalse);
    expect(dep('bip39_mnemonic'), isFalse);
    expect(Directory('lib/features/cloud_backup/crypto').existsSync(), isFalse);
    expect(dep('flutter_secure_storage'), isFalse);
    expect(RegExp(r'^\s+in_app_purchase:', multiLine: true).hasMatch(pubspec),
        isFalse,
        reason: 'the umbrella package would bring Google Play Billing');
  });
}
