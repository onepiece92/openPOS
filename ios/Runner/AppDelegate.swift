import BackgroundTasks
import Flutter
import Security
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  /// Automatic Cloud backup's background task (also in Info.plist,
  /// BGTaskSchedulerPermittedIdentifiers).
  static let cloudBackupTaskId = "com.brandbuilder.openpos.cloudbackup"
  private var cloudBackgroundChannel: FlutterMethodChannel?
  /// Dart is answering wake-ups (Cloud backup is on, the app is running).
  private var cloudBackgroundReady = false

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // Must be registered before launch finishes. Registering only says
    // who answers; nothing runs unless Cloud backup's Dart code asked for
    // a run (see registerCloudBackground).
    BGTaskScheduler.shared.register(
      forTaskWithIdentifier: AppDelegate.cloudBackupTaskId, using: nil
    ) { [weak self] task in
      guard let self = self else { return task.setTaskCompleted(success: false) }
      self.runCloudBackgroundTask(task)
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    registerBackupExclusion(engineBridge.pluginRegistry)
    registerCloudKeychain(engineBridge.pluginRegistry)
    registerCloudBackground(engineBridge.pluginRegistry)
  }

  /// `com.openpos/cloud_background`: automatic Cloud backup "about daily".
  /// Dart asks for a BGProcessingTask (network required) only while Cloud
  /// backup is on and the account can back up, and cancels it otherwise.
  /// This side never makes a request: when iOS wakes the app it asks Dart
  /// to "run", and Dart's own checks decide whether anything is sent.
  private func registerCloudBackground(_ registry: FlutterPluginRegistry) {
    guard let registrar = registry.registrar(forPlugin: "CloudBackground") else { return }
    let channel = FlutterMethodChannel(
      name: "com.openpos/cloud_background",
      binaryMessenger: registrar.messenger())
    cloudBackgroundChannel = channel
    channel.setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "ready":
        self?.cloudBackgroundReady = true
        result(nil)
      case "unready":
        self?.cloudBackgroundReady = false
        result(nil)
      case "schedule":
        let args = call.arguments as? [String: Any]
        let seconds = (args?["seconds"] as? NSNumber)?.doubleValue ?? 86400
        let request = BGProcessingTaskRequest(identifier: AppDelegate.cloudBackupTaskId)
        request.requiresNetworkConnectivity = true
        request.requiresExternalPower = false
        request.earliestBeginDate = Date(timeIntervalSinceNow: max(60, seconds))
        do {
          try BGTaskScheduler.shared.submit(request)
          result(true)
        } catch {
          // Simulator, Background App Refresh off, or too many requests:
          // the app-open check still runs.
          result(false)
        }
      case "cancel":
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: AppDelegate.cloudBackupTaskId)
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  /// iOS woke the app for automatic backup. With the app's Flutter engine
  /// running (the app was in the background) Dart decides and runs it.
  /// After a cold background launch there is no engine (it starts with the
  /// app's window), so the task just ends; the next app open catches up.
  private func runCloudBackgroundTask(_ task: BGTask) {
    DispatchQueue.main.async {
      guard let channel = self.cloudBackgroundChannel, self.cloudBackgroundReady else {
        task.setTaskCompleted(success: false)
        return
      }
      var finished = false
      func finish(_ ok: Bool) {
        if finished { return }
        finished = true
        task.setTaskCompleted(success: ok)
      }
      task.expirationHandler = {
        DispatchQueue.main.async {
          channel.invokeMethod("expire", arguments: nil)
          finish(false)
        }
      }
      channel.invokeMethod("run", arguments: nil) { reply in
        finish((reply as? Bool) ?? false)
      }
    }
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
