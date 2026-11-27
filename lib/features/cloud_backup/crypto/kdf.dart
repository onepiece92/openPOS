// Ported from the Open POS Cloud backup companion (app/lib/crypto/), same
// file format and envelope. The security review may swap the primitives for
// libsodium later; the format stays.

import 'dart:isolate';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

/// Argon2id cost parameters. Stored inside the key envelope so they can be
/// raised later by re-wrapping the master key.
class KdfParams {
  const KdfParams({
    required this.memoryKiB,
    required this.iterations,
    required this.parallelism,
  });

  /// Plan default: 64 MiB, t=3, p=1.
  static const standard =
      KdfParams(memoryKiB: 64 * 1024, iterations: 3, parallelism: 1);

  /// Fallback for devices with under 3 GB RAM: 32 MiB, t=4.
  static const lowMemory =
      KdfParams(memoryKiB: 32 * 1024, iterations: 4, parallelism: 1);

  /// Cheap parameters for unit tests only.
  static const testing =
      KdfParams(memoryKiB: 16, iterations: 1, parallelism: 1);

  final int memoryKiB;
  final int iterations;
  final int parallelism;

  Map<String, dynamic> toJson() => {
        'm': memoryKiB,
        't': iterations,
        'p': parallelism,
      };

  factory KdfParams.fromJson(Map<String, dynamic> j) => KdfParams(
        memoryKiB: j['m'] as int,
        iterations: j['t'] as int,
        parallelism: j['p'] as int,
      );
}

/// Turns a passphrase into a 32-byte key-encryption key.
abstract class PassphraseKdf {
  Future<Uint8List> derive(String passphrase, Uint8List salt, KdfParams params);
}

/// Argon2id from the `cryptography` package (pure Dart).
///
/// Pure Dart is slower than native libsodium. In the app, call it from a
/// background isolate; a native binding can later replace this class without
/// changing the file format, because the parameters live in the envelope.
class Argon2idKdf implements PassphraseKdf {
  const Argon2idKdf();

  @override
  Future<Uint8List> derive(
      String passphrase, Uint8List salt, KdfParams params) async {
    final algo = Argon2id(
      memory: params.memoryKiB,
      parallelism: params.parallelism,
      iterations: params.iterations,
      hashLength: 32,
    );
    final key = await algo.deriveKeyFromPassword(
      password: passphrase,
      nonce: salt,
    );
    return Uint8List.fromList(await key.extractBytes());
  }
}

/// Runs [inner] in a background isolate so the UI stays responsive.
class IsolateKdf implements PassphraseKdf {
  const IsolateKdf([this.inner = const Argon2idKdf()]);
  final PassphraseKdf inner;

  @override
  Future<Uint8List> derive(
          String passphrase, Uint8List salt, KdfParams params) =>
      Isolate.run(() => inner.derive(passphrase, salt, params));
}
