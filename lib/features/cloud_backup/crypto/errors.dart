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

/// The file opened is not the backup that was chosen: its sealed account
/// or backup id differs from the one asked for (the server served another
/// backup, or another account's). Checked before anything is decrypted.
class BackupMismatchException extends CryptoException {
  BackupMismatchException()
      : super("This file isn't the backup you chose. Nothing was restored.");
}

/// A version 1 `.opcb`: made only by test builds before the format bound
/// each file to its account and backup. Never restored.
class OldBackupFormatException extends CryptoException {
  OldBackupFormatException()
      : super('This backup was made by a test version of Open POS and '
            "can't be restored. Delete it and back up again.");
}
