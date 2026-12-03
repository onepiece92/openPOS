// Ported from the Open POS Cloud backup companion (app/lib/crypto/), same
// file format and envelope. The security review may swap the primitives for
// libsodium later; the format stays.

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:bip39_mnemonic/bip39_mnemonic.dart';
import 'package:cryptography/cryptography.dart';

import 'package:pos_app/features/cloud_backup/crypto/errors.dart';
import 'package:pos_app/features/cloud_backup/crypto/kdf.dart';

final _aead = Xchacha20.poly1305Aead();

Uint8List randomBytes(int n) {
  final r = Random.secure();
  return Uint8List.fromList(List<int>.generate(n, (_) => r.nextInt(256)));
}

/// Wraps [secret] with [key]: nonce(24) || ciphertext || mac(16).
Future<Uint8List> wrapKey(
    Uint8List key, Uint8List secret, List<int> aad) async {
  final box = await _aead.encrypt(secret,
      secretKey: SecretKey(key), nonce: randomBytes(24), aad: aad);
  return Uint8List.fromList(box.concatenation());
}

/// Reverses [wrapKey]. Throws [WrongSecretException] on a bad key.
Future<Uint8List> unwrapKey(
    Uint8List key, Uint8List wrapped, List<int> aad) async {
  try {
    final box =
        SecretBox.fromConcatenation(wrapped, nonceLength: 24, macLength: 16);
    return Uint8List.fromList(
        await _aead.decrypt(box, secretKey: SecretKey(key), aad: aad));
  } on SecretBoxAuthenticationError {
    throw WrongSecretException();
  }
}

/// A key check value: hex(HMAC-SHA256(mk, "openpos-kcv"))[:32]. Stored
/// with the envelope and with the key cached on this device, so a cached
/// key that does not belong to the account's envelope is never used.
/// Reveals nothing about the key.
Future<String> keyCheckOf(Uint8List mk) async {
  final mac = await Hmac.sha256()
      .calculateMac(utf8.encode('openpos-kcv'), secretKey: SecretKey(mk));
  final hex = StringBuffer();
  for (final b in mac.bytes) {
    hex.write(b.toRadixString(16).padLeft(2, '0'));
  }
  return hex.toString().substring(0, 32);
}

const _aadPass = [0x70, 0x61, 0x73, 0x73]; // "pass"
const _aadRec = [0x72, 0x65, 0x63]; // "rec"

/// What the server stores about a user's keys. Nothing here can decrypt a
/// backup without the passphrase or the recovery words.
class KeyEnvelope {
  KeyEnvelope({
    required this.params,
    required this.salt,
    required this.wrappedMkPass,
    required this.wrappedMkRecovery,
    this.keyCheck,
    this.version = 1,
  });

  final KdfParams params;
  final Uint8List salt;
  final Uint8List wrappedMkPass;
  final Uint8List wrappedMkRecovery;

  /// [keyCheckOf] the master key; null on envelopes made before it existed.
  final String? keyCheck;
  final int version;

  Map<String, dynamic> toJson() => {
        'kdf': 'argon2id',
        'kdf_params': params.toJson(),
        'salt': base64.encode(salt),
        'wrapped_mk_pass': base64.encode(wrappedMkPass),
        'wrapped_mk_recovery': base64.encode(wrappedMkRecovery),
        if (keyCheck != null) 'key_check': keyCheck,
        'version': version,
      };

  factory KeyEnvelope.fromJson(Map<String, dynamic> j) => KeyEnvelope(
        params: KdfParams.fromJson(
            Map<String, dynamic>.from(j['kdf_params'] as Map)),
        salt: base64.decode(j['salt'] as String),
        wrappedMkPass: base64.decode(j['wrapped_mk_pass'] as String),
        wrappedMkRecovery: base64.decode(j['wrapped_mk_recovery'] as String),
        keyCheck: j['key_check'] as String?,
        version: (j['version'] as int?) ?? 1,
      );
}

/// Result of first-time setup.
class NewKeys {
  NewKeys(this.masterKey, this.recoveryWords, this.envelope);
  final Uint8List masterKey;

  /// 24 BIP-39 words. Show once; never store.
  final List<String> recoveryWords;
  final KeyEnvelope envelope;
}

/// Creates, unlocks and re-wraps the master key (MK).
class KeyManager {
  const KeyManager({
    this.kdf = const Argon2idKdf(),
    this.newParams = KdfParams.standard,
  });
  final PassphraseKdf kdf;

  /// The settings every new pass wrap is made with ([createKeys] and
  /// [rewrapPassphrase]). Always [KdfParams.standard] in the app; tests pass
  /// [KdfParams.testing]. Never taken from a server-held envelope, so a
  /// tampered envelope cannot weaken the next wrap.
  final KdfParams newParams;

  Future<NewKeys> createKeys(String passphrase) async {
    final params = newParams;
    final mk = randomBytes(32);
    final recovery =
        Mnemonic.generate(Language.english, length: MnemonicLength.words24);
    final salt = randomBytes(16);
    final kek = await kdf.derive(normalizePassphrase(passphrase), salt, params);
    final env = KeyEnvelope(
      params: params,
      salt: salt,
      wrappedMkPass: await wrapKey(kek, mk, _aadPass),
      wrappedMkRecovery:
          await wrapKey(Uint8List.fromList(recovery.entropy), mk, _aadRec),
      keyCheck: await keyCheckOf(mk),
    );
    return NewKeys(mk, recovery.words, env);
  }

  /// Throws [UnsupportedKdfException] when the envelope's settings are
  /// outside [KdfParams.withinBounds], [WrongSecretException] on a wrong
  /// passphrase or a key that fails its check value.
  Future<Uint8List> unlockWithPassphrase(
      KeyEnvelope env, String passphrase) async {
    env.params.check();
    final kek =
        await kdf.derive(normalizePassphrase(passphrase), env.salt, env.params);
    return _checked(env, await unwrapKey(kek, env.wrappedMkPass, _aadPass));
  }

  /// [words] are exactly the 24 recovery words (any case, extra spaces
  /// allowed).
  Future<Uint8List> unlockWithRecovery(
      KeyEnvelope env, List<String> words) async {
    final clean = [
      for (final w in words)
        if (w.trim().isNotEmpty) w.trim().toLowerCase()
    ];
    if (clean.length != 24) throw WrongSecretException();
    final Mnemonic m;
    try {
      m = Mnemonic.fromWords(words: clean);
    } catch (_) {
      throw WrongSecretException();
    }
    return _checked(
        env,
        await unwrapKey(
            Uint8List.fromList(m.entropy), env.wrappedMkRecovery, _aadRec));
  }

  static Future<Uint8List> _checked(KeyEnvelope env, Uint8List mk) async {
    final kcv = env.keyCheck;
    // '' is "no check value" (as null), never a mismatch.
    if (kcv != null && kcv.isNotEmpty && await keyCheckOf(mk) != kcv) {
      throw WrongSecretException();
    }
    return mk;
  }

  /// Passphrase change: only the pass wrap is replaced. No backup is touched.
  ///
  /// The new wrap always uses [newParams], never `env.params`: the envelope
  /// comes from the server, which must not be able to choose weaker settings
  /// for the new passphrase.
  Future<KeyEnvelope> rewrapPassphrase(
      KeyEnvelope env, Uint8List mk, String newPassphrase) async {
    final p = newParams;
    p.check();
    final salt = randomBytes(16);
    final kek = await kdf.derive(normalizePassphrase(newPassphrase), salt, p);
    return KeyEnvelope(
      params: p,
      salt: salt,
      wrappedMkPass: await wrapKey(kek, mk, _aadPass),
      wrappedMkRecovery: env.wrappedMkRecovery,
      keyCheck: env.keyCheck ?? await keyCheckOf(mk),
      version: env.version,
    );
  }
}
