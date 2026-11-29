// Ported from the Open POS Cloud backup companion (app/lib/crypto/), same
// file format and envelope. The security review may swap the primitives for
// libsodium later; the format stays.

import 'dart:isolate';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:unorm_dart/unorm_dart.dart' as unorm;

import 'package:pos_app/features/cloud_backup/crypto/errors.dart';

/// Tests only: accept [KdfParams.testing] (16 KiB) from a key envelope.
/// Set for the whole suite in test/flutter_test_config.dart; never in the
/// app.
@visibleForTesting
bool debugAllowTestKdfParams = false;

/// The key settings were outside what this app accepts.
class UnsupportedKdfException extends CryptoException {
  UnsupportedKdfException()
      : super('These key settings are not supported by this version of '
            'the app.');
}

/// The same passphrase typed on any keyboard gives the same key: NFKC.
String normalizePassphrase(String p) => unorm.nfkc(p);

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

  /// What an envelope from the server may ask for: memory 19 to 256 MiB,
  /// 1 to 10 iterations, parallelism 1 to 4. Anything else could make the
  /// key trivially weak or hang the device, so it is refused.
  static const minMemoryKiB = 19 * 1024;
  static const maxMemoryKiB = 256 * 1024;
  static const maxIterations = 10;
  static const maxParallelism = 4;

  bool get withinBounds =>
      memoryKiB >= minMemoryKiB &&
      memoryKiB <= maxMemoryKiB &&
      iterations >= 1 &&
      iterations <= maxIterations &&
      parallelism >= 1 &&
      parallelism <= maxParallelism;

  /// Throws [UnsupportedKdfException] outside the bounds.
  void check() {
    if (withinBounds) return;
    if (debugAllowTestKdfParams &&
        memoryKiB == testing.memoryKiB &&
        iterations == testing.iterations &&
        parallelism == testing.parallelism) {
      return;
    }
    throw UnsupportedKdfException();
  }

  Map<String, dynamic> toJson() => {
        'm': memoryKiB,
        't': iterations,
        'p': parallelism,
      };

  factory KdfParams.fromJson(Map<String, dynamic> j) {
    final m = j['m'], t = j['t'], p = j['p'];
    if (m is! int || t is! int || p is! int) {
      throw UnsupportedKdfException();
    }
    return KdfParams(memoryKiB: m, iterations: t, parallelism: p);
  }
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
