import 'package:flutter/services.dart';

/// Where Cloud backup keeps its one secret on the device: the sign-in
/// session. Nothing else of the cloud is secret.
abstract class CloudSecureStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);

  /// Removes every Cloud backup item (sign-out, delete account, factory
  /// reset, Start fresh). Throws if that could not be confirmed.
  Future<void> deleteAll();
}

/// Item names in the store.
abstract final class CloudSecrets {
  static const session = 'session';

  /// Test builds of the earlier, encrypted design kept a key under this
  /// name. Nothing writes or reads it now; it is only ever deleted.
  static const legacyMasterKey = 'master_key';
}

/// The iOS Keychain, through a tiny method channel (native side:
/// `ios/Runner/AppDelegate.swift`, `com.openpos/cloud_keychain`). Items are
/// generic passwords under one service, readable only after the first
/// unlock and never synced or moved to another device
/// (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`). No package.
class KeychainStore implements CloudSecureStore {
  const KeychainStore([this._channel = kCloudKeychainChannel]);
  final MethodChannel _channel;

  @override
  Future<String?> read(String key) =>
      _channel.invokeMethod<String>('read', {'key': key});

  @override
  Future<void> write(String key, String value) =>
      _channel.invokeMethod<void>('write', {'key': key, 'value': value});

  @override
  Future<void> delete(String key) =>
      _channel.invokeMethod<void>('delete', {'key': key});

  @override
  Future<void> deleteAll() async {
    final ok = await _channel.invokeMethod<bool>('deleteAll');
    if (ok != true) throw StateError('Cloud backup sign-in was not erased');
  }
}

const kCloudKeychainChannel = MethodChannel('com.openpos/cloud_keychain');

/// In memory: tests.
class MemorySecureStore implements CloudSecureStore {
  final Map<String, String> items = {};
  int reads = 0;

  @override
  Future<String?> read(String key) async {
    reads++;
    return items[key];
  }

  @override
  Future<void> write(String key, String value) async => items[key] = value;

  @override
  Future<void> delete(String key) async => items.remove(key);

  @override
  Future<void> deleteAll() async => items.clear();
}
