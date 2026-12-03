import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Every alert dialog goes through AppDialog
/// (lib/shared/widgets/app_dialog.dart), whose content scrolls, so none can
/// overflow or hide a field on a small phone or with large text.
void main() {
  test('no AlertDialog( outside AppDialog', () {
    const helper = 'lib/shared/widgets/app_dialog.dart';
    final offenders = <String>[];
    for (final f in Directory('lib').listSync(recursive: true)) {
      if (f is! File || !f.path.endsWith('.dart')) continue;
      final path = f.path.replaceAll(r'\', '/');
      if (path == helper) continue;
      final lines = f.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final code = lines[i].split('//').first;
        if (RegExp(r'\bAlertDialog\s*(\.\w+\s*)?\(').hasMatch(code)) {
          offenders.add('$path:${i + 1}: ${lines[i].trim()}');
        }
      }
    }
    expect(offenders, isEmpty,
        reason: 'Use AppDialog from $helper instead of a raw AlertDialog');
  });
}
