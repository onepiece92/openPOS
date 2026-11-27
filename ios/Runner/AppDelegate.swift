import Flutter
import Security
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    registerBackupExclusion(engineBridge.pluginRegistry)
    registerCloudKeychain(engineBridge.pluginRegistry)
  }

  /// `com.openpos/cloud_keychain`: Cloud backup's sign-in session and
  /// unlocked key, as Keychain generic passwords under one service. Only
  /// the cloud module's Dart code calls it, and only while Cloud backup is
  /// on (or to erase it). Local Keychain only; no network. Items are
  /// this-device-only and never synced.
  private func registerCloudKeychain(_ registry: FlutterPluginRegistry) {
    guard let registrar = registry.registrar(forPlugin: "CloudKeychain") else { return }
    let channel = FlutterMethodChannel(
      name: "com.openpos/cloud_keychain",
      binaryMessenger: registrar.messenger())
    let service = "com.openpos.cloud_backup"
    func base(_ key: String?) -> [String: Any] {
      var q: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: service,
      ]
      if let key = key { q[kSecAttrAccount as String] = key }
      return q
    }
    channel.setMethodCallHandler { call, result in
      let args = call.arguments as? [String: Any]
      let key = args?["key"] as? String
      switch call.method {
      case "read":
        guard let key = key else { return result(FlutterMethodNotImplemented) }
        var q = base(key)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        if status == errSecSuccess, let data = out as? Data {
          result(String(data: data, encoding: .utf8))
        } else if status == errSecItemNotFound {
          result(nil)
        } else {
          result(FlutterError(code: "keychain", message: "read failed (\(status))", details: nil))
        }
      case "write":
        guard let key = key, let value = args?["value"] as? String else {
          return result(FlutterMethodNotImplemented)
        }
        SecItemDelete(base(key) as CFDictionary)
        var q = base(key)
        q[kSecValueData as String] = Data(value.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(q as CFDictionary, nil)
        status == errSecSuccess
          ? result(nil)
          : result(FlutterError(code: "keychain", message: "write failed (\(status))", details: nil))
      case "delete":
        guard let key = key else { return result(FlutterMethodNotImplemented) }
        let status = SecItemDelete(base(key) as CFDictionary)
        status == errSecSuccess || status == errSecItemNotFound
          ? result(nil)
          : result(FlutterError(code: "keychain", message: "delete failed (\(status))", details: nil))
      case "deleteAll":
        let status = SecItemDelete(base(nil) as CFDictionary)
        result(status == errSecSuccess || status == errSecItemNotFound)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  /// `com.openpos/backup_exclusion`: marks the shop's data as excluded from
  /// iCloud and computer backups (`isExcludedFromBackup`). Local file
  /// attributes only; no network. Paths that do not exist are skipped.
  /// Replies with how many paths were marked.
  private func registerBackupExclusion(_ registry: FlutterPluginRegistry) {
    guard let registrar = registry.registrar(forPlugin: "BackupExclusion") else { return }
    let channel = FlutterMethodChannel(
      name: "com.openpos/backup_exclusion",
      binaryMessenger: registrar.messenger())
    channel.setMethodCallHandler { call, result in
      guard call.method == "exclude",
        let args = call.arguments as? [String: Any],
        let paths = args["paths"] as? [String]
      else {
        result(FlutterMethodNotImplemented)
        return
      }
      var marked = 0
      for path in paths where FileManager.default.fileExists(atPath: path) {
        var url = URL(fileURLWithPath: path)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        do {
          try url.setResourceValues(values)
          marked += 1
        } catch {
          // Best effort: the next launch tries again.
        }
      }
      result(marked)
    }
  }
}
