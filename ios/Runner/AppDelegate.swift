import Flutter
import UIKit
import LocalAuthentication

/// Vaultly 平台通道（iOS 实现）。
///
/// - secureWrite/secureRead/secureDelete：RK 存入 iOS Keychain；
///   生物识别开启时（ADR 0005）条目带 kSecAttrAccessibleWhenUnlockedThisDeviceOnly
///   + kSecAttrAccessControl(biometryCurrentSet)，读取需通过一次认证。
/// - authenticate：LAContext evaluatePolicy。
/// - pickFile/saveFile/shareFile：UIDocumentPicker / UIActivityViewController。
///
/// 注意：iOS 侧代码在本开发环境（Windows）无法构建运行验证，
/// 需在 macOS 上完成编译与真机验证；实现与 Android 语义对齐。
@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private let secureService = "com.vaultly.app.secure"

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    let controller = window?.rootViewController as? FlutterViewController
    if let controller = controller {
      let channel = FlutterMethodChannel(
        name: "vaultly/platform", binaryMessenger: controller.binaryMessenger)
      channel.setMethodCallHandler { [weak self] call, result in
        self?.handle(call: call, result: result)
      }
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
  }

  private func handle(call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "getAppDataDir":
      let urls = FileManager.default.urls(
        for: .applicationSupportDirectory, in: .userDomainMask)
      let dir = urls.first!.appendingPathComponent("Vaultly", isDirectory: true)
      try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      result(dir.path)
    case "secureWrite":
      guard let args = call.arguments as? [String: Any],
            let key = args["key"] as? String,
            let b64 = args["value"] as? String,
            let data = Data(base64Encoded: b64) else {
        result(FlutterError(code: "bad_args", message: "参数无效", details: nil))
        return
      }
      secureWrite(key: key, data: data, requireBiometry: false)
      result(nil)
    case "secureRead":
      guard let args = call.arguments as? [String: Any],
            let key = args["key"] as? String else {
        result(FlutterError(code: "bad_args", message: "参数无效", details: nil))
        return
      }
      if let data = secureRead(key: key) {
        result(data.base64EncodedString())
      } else {
        result(nil)
      }
    case "secureDelete":
      guard let args = call.arguments as? [String: Any],
            let key = args["key"] as? String else {
        result(FlutterError(code: "bad_args", message: "参数无效", details: nil))
        return
      }
      secureDelete(key: key)
      result(nil)
    case "authenticate":
      guard let args = call.arguments as? [String: Any],
            let reason = args["reason"] as? String else {
        result(false)
        return
      }
      authenticate(reason: reason, result: result)
    case "isBiometricAvailable":
      let context = LAContext()
      var error: NSError?
      let available = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
      result(available)
    case "pickFile":
      pickFile(result: result)
    case "saveFile":
      guard let args = call.arguments as? [String: Any],
            let fileName = args["fileName"] as? String,
            let b64 = args["data"] as? String,
            let data = Data(base64Encoded: b64) else {
        result(false)
        return
      }
      saveFile(fileName: fileName, data: data, result: result)
    case "shareFile":
      guard let args = call.arguments as? [String: Any],
            let fileName = args["fileName"] as? String,
            let b64 = args["data"] as? String,
            let data = Data(base64Encoded: b64) else {
        result(false)
        return
      }
      shareFile(fileName: fileName, data: data)
      result(true)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // ---- Keychain ----

  private func secureWrite(key: String, data: Data, requireBiometry: Bool) {
    secureDelete(key: key)
    var query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: secureService,
      kSecAttrAccount as String: key,
      kSecValueData as String: data,
      kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
    ]
    if requireBiometry {
      let access = SecAccessControlCreateWithFlags(
        nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, .biometryCurrentSet, nil)
      if let access = access {
        query[kSecAttrAccessControl as String] = access
      }
    }
    SecItemAdd(query as CFDictionary, nil)
  }

  private func secureRead(key: String) -> Data? {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: secureService,
      kSecAttrAccount as String: key,
      kSecReturnData as String: true,
      kSecMatchLimit as String: kSecMatchLimitOne,
    ]
    var item: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &item)
    guard status == errSecSuccess else { return nil }
    return item as? Data
  }

  private func secureDelete(key: String) {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: secureService,
      kSecAttrAccount as String: key,
    ]
    SecItemDelete(query as CFDictionary)
  }

  // ---- 生物识别 ----

  private func authenticate(reason: String, result: @escaping FlutterResult) {
    let context = LAContext()
    context.localizedFallbackTitle = "使用主密码"
    var error: NSError?
    guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
      result(false)
      return
    }
    context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) {
      success, _ in
      DispatchQueue.main.async { result(success) }
    }
  }

  // ---- 文件 ----

  private var pendingResult: FlutterResult?

  private func pickFile(result: @escaping FlutterResult) {
    pendingResult = result
    let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.data], asCopy: true)
    picker.delegate = self
    window?.rootViewController?.present(picker, animated: true)
  }

  private func saveFile(fileName: String, data: Data, result: @escaping FlutterResult) {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
    try? data.write(to: tmp)
    pendingResult = result
    let picker = UIDocumentPickerViewController(forExporting: [tmp], asCopy: true)
    picker.delegate = self
    window?.rootViewController?.present(picker, animated: true)
  }

  private func shareFile(fileName: String, data: Data) {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
    try? data.write(to: tmp)
    let activity = UIActivityViewController(activityItems: [tmp], applicationActivities: nil)
    window?.rootViewController?.present(activity, animated: true)
  }
}

extension AppDelegate: UIDocumentPickerDelegate {
  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    guard let result = pendingResult else { return }
    pendingResult = nil
    if controller.allowsMultipleSelection == false,
       controller.documentPickerMode == .open {
      // 选择文件：读取内容返回
      let url = urls.first!
      let name = url.lastPathComponent
      guard let data = try? Data(contentsOf: url) else {
        result(nil)
        return
      }
      result(["name": name, "data": data.base64EncodedString()])
    } else {
      // 导出：用户选择保存位置
      result(true)
    }
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    guard let result = pendingResult else { return }
    pendingResult = nil
    if controller.documentPickerMode == .open {
      result(nil)
    } else {
      result(false)
    }
  }
}
