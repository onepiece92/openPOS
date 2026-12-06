import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:pos_app/core/providers/feature_flags.dart';
import 'package:pos_app/features/cloud_backup/presentation/cloud_backup_screen.dart';
import 'package:pos_app/features/cloud_backup/presentation/cloud_backup_section.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_controller.dart';

/// Cloud backups are not encrypted by the app (owner decision, 2026-12-06).
/// Nothing the app shows may say or suggest that they are: no "encrypted",
/// "end-to-end", "passphrase", "recovery words", and no claim that the
/// checksum protects against tampering. The only place the word may appear
/// is the plain statement that backups are NOT encrypted by the app.
void main() {
  /// Dart source with its comments taken out: what is left is code and the
  /// strings the app can show.
  String withoutComments(String source) =>
      source.split('\n').where((l) => !l.trimLeft().startsWith('//')).map((l) {
        final i = l.indexOf(' // ');
        return i < 0 ? l : l.substring(0, i);
      }).join('\n');

  // The statements that say backups are NOT encrypted.
  const allowed = [
    'not encrypted by the app',
    // One string split over two source lines (feature_flags.dart).
    "'encrypted by the app.'",
    // How the backup travels, never what it is: only ever in a sentence
    // that also says "not encrypted by the app" (checked below).
    'encrypted connection',
    // The on-device restore refusing a password-protected zip: not a claim
    // about Cloud backup.
    'Encrypted backups are not supported',
  ];

  test(
      'no source file in lib/ claims encryption, a passphrase or recovery '
      'words', () {
    final banned = RegExp(
        r'encrypt|decrypt|end-to-end|end to end|passphrase|recovery word|'
        r'recovery phrase|tamper|zero-knowledge|zero knowledge',
        caseSensitive: false);
    final hits = <String>[];
    for (final f in Directory('lib')
        .listSync(recursive: true)
        .whereType<File>()
        .where(
            (f) => f.path.endsWith('.dart') && !f.path.endsWith('.g.dart'))) {
      var text = withoutComments(f.readAsStringSync());
      for (final a in allowed) {
        text = text.replaceAll(a, '');
      }
      final lines = text.split('\n');
      for (var i = 0; i < lines.length; i++) {
        if (banned.hasMatch(lines[i])) {
          hits.add('${f.path}: ${lines[i].trim()}');
        }
      }
    }
    expect(hits, isEmpty);
  });

  test('the plain statement is shown, in these exact words', () {
    expect(
        kCloudStoredPlain,
        'Your backups are stored on our server. They are sent over an '
        'encrypted connection and are not encrypted by the app.');
    expect(kCloudTurnOnBody, endsWith(kCloudStoredPlain),
        reason: 'said before the feature is turned on');
    expect(
        Feature.cloudBackup.description,
        'Keeps a copy of your shop on our server. Optional and paid. Not '
        'encrypted by the app.');
  });

  test(
      '"encrypted connection" only ever appears in a sentence that also '
      'says "not encrypted by the app"', () {
    // The connection is encrypted; the backup is not. A sentence that
    // said only the first could be read as a claim about the backup.
    final sentences = <String>[];
    for (final f in Directory('lib')
        .listSync(recursive: true)
        .whereType<File>()
        .where(
            (f) => f.path.endsWith('.dart') && !f.path.endsWith('.g.dart'))) {
      // One string split over source lines is read as one string.
      final text = withoutComments(f.readAsStringSync())
          .replaceAll(RegExp(r"'\s*\n\s*'"), '');
      for (final m in RegExp(r'encrypted connection', caseSensitive: false)
          .allMatches(text)) {
        // The sentence around it: from the full stop (or the opening
        // quote) before it to the full stop (or closing quote) after it.
        final before = text.substring(0, m.start);
        final from = [before.lastIndexOf('. '), before.lastIndexOf("'")]
                .reduce((a, b) => a > b ? a : b) +
            1;
        final after = RegExp(r"[.']").firstMatch(text.substring(m.end));
        final to = after == null ? text.length : m.end + after.start;
        sentences.add(text.substring(from, to).trim());
      }
    }
    expect(sentences, isNotEmpty, reason: 'the plain statement says it');
    for (final s in sentences) {
      expect(s, contains('not encrypted by the app'), reason: s);
    }
    // And the statement itself, sentence by sentence.
    final own = kCloudStoredPlain
        .split('. ')
        .where((s) => s.contains('encrypted connection'));
    expect(own.single, contains('not encrypted by the app'));
    expect(kCloudStoredPlain, isNot(contains('secure connection')));
  });

  test('a damaged download is called damaged, nothing more', () {
    expect(kCloudDamaged, "This backup is damaged and can't be restored.");
  });

  test('the removed key steps are gone from the code', () {
    expect(Directory('lib/features/cloud_backup/crypto').existsSync(), isFalse);
    expect(
        File('lib/features/cloud_backup/presentation/key_setup_page.dart')
            .existsSync(),
        isFalse);
    expect(CloudStage.values.map((s) => s.name), [
      'notConfigured',
      'starting',
      'signedOut',
      'loading',
      'subscribe',
      'ready',
      'unreachable',
    ]);
  });
}
