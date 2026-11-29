// Ported from the Open POS Cloud backup companion (app/lib/crypto/), same
// file format and envelope. The security review may swap the primitives for
// libsodium later; the format stays.

/// Errors raised by the end-to-end crypto module.
class CryptoException implements Exception {
  CryptoException(this.message);
  final String message;
  @override
  String toString() => 'CryptoException: $message';
}

/// The passphrase or recovery words did not unlock the key.
class WrongSecretException extends CryptoException {
  WrongSecretException() : super('Wrong passphrase or recovery words.');
}

/// The work was asked to stop (Cloud backup switched off, a restore
/// starting).
class CancelledException extends CryptoException {
  CancelledException() : super('The backup was stopped.');
}

/// The backup file is damaged, truncated or not an Open POS backup.
class CorruptBackupException extends CryptoException {
  CorruptBackupException(super.message);
}
