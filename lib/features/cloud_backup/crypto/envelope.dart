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
    final box = SecretBox.fromConcatenation(wrapped,
        nonceLength: 24, macLength: 16);
    return Uint8List.fromList(
        await _aead.decrypt(box, secretKey: SecretKey(key), aad: aad));
  } on SecretBoxAuthenticationError {
    throw WrongSecretException();
  }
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
    this.version = 1,
  });

  final KdfParams params;
  final Uint8List salt;
  final Uint8List wrappedMkPass;
  final Uint8List wrappedMkRecovery;
  final int version;

  Map<String, dynamic> toJson() => {
        'kdf': 'argon2id',
        'kdf_params': params.toJson(),
        'salt': base64.encode(salt),
        'wrapped_mk_pass': base64.encode(wrappedMkPass),
        'wrapped_mk_recovery': base64.encode(wrappedMkRecovery),
        'version': version,
      };

  factory KeyEnvelope.fromJson(Map<String, dynamic> j) => KeyEnvelope(
        params: KdfParams.fromJson(
            Map<String, dynamic>.from(j['kdf_params'] as Map)),
        salt: base64.decode(j['salt'] as String),
        wrappedMkPass: base64.decode(j['wrapped_mk_pass'] as String),
        wrappedMkRecovery: base64.decode(j['wrapped_mk_recovery'] as String),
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
  const KeyManager({this.kdf = const Argon2idKdf()});
  final PassphraseKdf kdf;

  Future<NewKeys> createKeys(String passphrase,
      {KdfParams params = KdfParams.standard}) async {
    final mk = randomBytes(32);
    final recovery = Mnemonic.generate(Language.english,
        length: MnemonicLength.words24);
    final salt = randomBytes(16);
    final kek = await kdf.derive(passphrase, salt, params);
    final env = KeyEnvelope(
      params: params,
      salt: salt,
      wrappedMkPass: await wrapKey(kek, mk, _aadPass),
      wrappedMkRecovery: await wrapKey(
          Uint8List.fromList(recovery.entropy), mk, _aadRec),
    );
    return NewKeys(mk, recovery.words, env);
  }

  Future<Uint8List> unlockWithPassphrase(
      KeyEnvelope env, String passphrase) async {
    final kek = await kdf.derive(passphrase, env.salt, env.params);
    return unwrapKey(kek, env.wrappedMkPass, _aadPass);
  }

  /// [words] are the 24 recovery words (any case, extra spaces allowed).
  Future<Uint8List> unlockWithRecovery(
      KeyEnvelope env, List<String> words) async {
    final Mnemonic m;
    try {
      m = Mnemonic.fromWords(
          words: words.map((w) => w.trim().toLowerCase()).toList());
    } catch (_) {
      throw WrongSecretException();
    }
    return unwrapKey(
        Uint8List.fromList(m.entropy), env.wrappedMkRecovery, _aadRec);
  }

  /// Passphrase change: only the pass wrap is replaced. No backup is touched.
  Future<KeyEnvelope> rewrapPassphrase(KeyEnvelope env, Uint8List mk,
      String newPassphrase,
      {KdfParams? params}) async {
    final p = params ?? env.params;
    final salt = randomBytes(16);
    final kek = await kdf.derive(newPassphrase, salt, p);
    return KeyEnvelope(
      params: p,
      salt: salt,
      wrappedMkPass: await wrapKey(kek, mk, _aadPass),
      wrappedMkRecovery: env.wrappedMkRecovery,
      version: env.version,
    );
  }
}
