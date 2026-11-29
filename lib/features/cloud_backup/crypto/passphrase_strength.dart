import 'dart:convert';
import 'dart:io' show gzip;
import 'dart:math';

import 'package:bip39_mnemonic/bip39_mnemonic.dart';

import 'package:pos_app/features/cloud_backup/crypto/common_passwords.dart';

/// The passphrase that locks the cloud backups. Nobody can reset it, and
/// its wrapped key sits on the server, so it must stand up to guessing.
const kMinPassphraseLength = 12;

/// The 10,000 most common passwords, lower-cased. Decoded once, on first
/// use (key setup only).
Set<String> get commonPasswords => _common ??= LineSplitter.split(
        utf8.decode(gzip.decode(base64.decode(kCommonPasswordsGzB64))))
    .toSet();
Set<String>? _common;

enum PassphraseStrength { tooWeak, fair, strong }

class PassphraseVerdict {
  const PassphraseVerdict(this.strength, this.problem, this.score);
  final PassphraseStrength strength;

  /// Why it is refused (null: accepted).
  final String? problem;

  /// 0..1, for the meter.
  final double score;
  bool get ok => problem == null;
}

/// Words: runs of letters (any script).
int passphraseWordCount(String p) =>
    RegExp(r'\p{L}+', unicode: true).allMatches(p).length;

/// Lower, upper, digit, other.
int passphraseClassCount(String p) => [
      RegExp(r'\p{Ll}', unicode: true),
      RegExp(r'\p{Lu}', unicode: true),
      RegExp(r'\p{Nd}', unicode: true),
      RegExp(r'[^\p{L}\p{Nd}\s]', unicode: true),
    ].where((r) => r.hasMatch(p)).length;

/// A common password, or one with only digits or symbols tacked on, or
/// one word repeated.
bool isCommonPassphrase(String p, [Set<String>? common]) {
  final list = common ?? commonPasswords;
  final lower = p.toLowerCase().trim();
  final squashed = lower.replaceAll(RegExp(r'[\s_\-.]+'), '');
  final core =
      squashed.replaceAll(RegExp(r'^[^\p{L}]+|[^\p{L}]+$', unicode: true), '');
  if (list.contains(lower) || list.contains(squashed)) return true;
  if (core.isNotEmpty && list.contains(core)) return true;
  // "aaaaaaaaaaaa", "abcabcabcabc", "passwordpassword"
  for (var n = 1; n <= squashed.length ~/ 2; n++) {
    if (squashed.length % n != 0) continue;
    final unit = squashed.substring(0, n);
    if (unit * (squashed.length ~/ n) == squashed) return true;
  }
  return false;
}

/// Accepted: at least [kMinPassphraseLength] characters, at least 3 words
/// or at least 3 kinds of character, and not a common password.
PassphraseVerdict checkPassphrase(String p, [Set<String>? common]) {
  final length = p.characters();
  final words = passphraseWordCount(p);
  final classes = passphraseClassCount(p);
  final isCommon = p.isNotEmpty && isCommonPassphrase(p, common);
  var score = (min(length, 24) / 24) * 0.5 +
      (max(min(words, 5) / 5, min(classes, 4) / 4)) * 0.5;
  if (isCommon) score = min(score, 0.1);
  String? problem;
  if (length < kMinPassphraseLength) {
    problem = 'Use at least $kMinPassphraseLength characters.';
  } else if (isCommon) {
    problem = 'That is a common password. Choose something less guessable.';
  } else if (words < 3 && classes < 3) {
    problem = 'Use at least 3 words, or mix letters, numbers and symbols.';
  }
  final strength = problem != null
      ? PassphraseStrength.tooWeak
      : (score >= 0.75 ? PassphraseStrength.strong : PassphraseStrength.fair);
  return PassphraseVerdict(strength, problem, score.clamp(0.0, 1.0));
}

extension on String {
  int characters() => runes.length;
}

/// Six random words from the BIP-39 English list (about 66 bits).
String generatePassphrase([Random? random]) {
  final r = random ?? Random.secure();
  final list = Language.english.list;
  return [for (var i = 0; i < 6; i++) list[r.nextInt(list.length)]].join(' ');
}
