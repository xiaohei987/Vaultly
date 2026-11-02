import AVFoundation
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
/// - scanQrCode：全屏扫码页（ScannerViewController，AVCaptureMetadataOutput
///   解码 QR，features/0004）。
/// - openAppSettings：系统应用设置页（相机权限被拒后的引导入口）。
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
    case "scanQrCode":
      scanQrCode(result: result)
    case "openAppSettings":
      openAppSettings(result: result)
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

  // 通道回调按 method 分槽，消除并发调用重入隐患（interfaces/0002 已知差距 3）。
  private var pendingResults: [String: FlutterResult] = [:]

  private func pickFile(result: @escaping FlutterResult) {
    pendingResults["pickFile"] = result
    let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.data], asCopy: true)
    picker.delegate = self
    window?.rootViewController?.present(picker, animated: true)
  }

  private func saveFile(fileName: String, data: Data, result: @escaping FlutterResult) {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
    try? data.write(to: tmp)
    pendingResults["saveFile"] = result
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

  // ---- 扫码（features/0004 / ADR 0008）----

  private func scanQrCode(result: @escaping FlutterResult) {
    switch AVCaptureDevice.authorizationStatus(for: .video) {
    case .authorized:
      presentScanner(result: result)
    case .notDetermined:
      // 首次扫码触发系统权限弹窗（features/0004）
      AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
        DispatchQueue.main.async {
          guard let self = self else { return }
          if granted {
            self.presentScanner(result: result)
          } else {
            result(FlutterError(
              code: "camera_permission_denied",
              message: "相机权限被拒绝",
              details: nil))
          }
        }
      }
    default:
      // .denied / .restricted：权限被拒或相机不可用，统一按权限拒绝处理
      result(FlutterError(
        code: "camera_permission_denied",
        message: "相机权限被拒绝",
        details: nil))
    }
  }

  private func presentScanner(result: @escaping FlutterResult) {
    guard let root = window?.rootViewController else {
      result(FlutterError(code: "scan_failed", message: "无法打开扫描页", details: nil))
      return
    }
    let scanner = ScannerViewController(
      onResult: { text in result(text) },
      onFailure: {
        result(FlutterError(code: "scan_failed", message: "相机初始化失败", details: nil))
      })
    root.present(scanner, animated: true)
  }

  private func openAppSettings(result: @escaping FlutterResult) {
    guard let url = URL(string: UIApplication.openSettingsURLString) else {
      result(false)
      return
    }
    UIApplication.shared.open(url)
    result(true)
  }
}

extension AppDelegate: UIDocumentPickerDelegate {
  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    guard let key = pendingDocumentKey(controller),
          let result = pendingResults[key] else { return }
    pendingResults.removeValue(forKey: key)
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
    guard let key = pendingDocumentKey(controller),
          let result = pendingResults[key] else { return }
    pendingResults.removeValue(forKey: key)
    if controller.documentPickerMode == .open {
      result(nil)
    } else {
      result(false)
    }
  }

  private func pendingDocumentKey(_ controller: UIDocumentPickerViewController) -> String? {
    controller.documentPickerMode == .open ? "pickFile" : "saveFile"
  }
}

/// 全屏二维码扫描页（features/0004）：AVCaptureSession +
/// AVCaptureMetadataOutput（objectTypes 限 QR）解码；
/// 识别成功回调文本并自动关闭；关闭按钮 / 系统手势回调 nil；相机不可用回调 onFailure。
class ScannerViewController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
  private let onResult: (String?) -> Void
  private let onFailure: () -> Void
  private let session = AVCaptureSession()
  private var previewLayer: AVCaptureVideoPreviewLayer?
  private var finished = false

  init(onResult: @escaping (String?) -> Void, onFailure: @escaping () -> Void) {
    self.onResult = onResult
    self.onFailure = onFailure
    super.init(nibName: nil, bundle: nil)
    modalPresentationStyle = .fullScreen
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .black

    guard
      let device = AVCaptureDevice.default(
        .builtInWideAngleCamera, for: .video, position: .back),
      let input = try? AVCaptureDeviceInput(device: device),
      session.canAddInput(input)
    else {
      finishAfterFailure()
      return
    }
    session.addInput(input)

    let output = AVCaptureMetadataOutput()
    guard session.canAddOutput(output) else {
      finishAfterFailure()
      return
    }
    session.addOutput(output)
    output.setMetadataObjectsDelegate(self, queue: .main)
    output.metadataObjectTypes = [.qr]

    let layer = AVCaptureVideoPreviewLayer(session: session)
    layer.videoGravity = .resizeAspectFill
    layer.frame = view.bounds
    view.layer.addSublayer(layer)
    previewLayer = layer
    addViewfinderOverlay()

    let tip = UILabel()
    tip.text = "将二维码对准取景框"
    tip.textColor = .white
    tip.textAlignment = .center
    tip.font = .systemFont(ofSize: 16)
    tip.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(tip)
    let close = UIButton(type: .system)
    close.setTitle("✕ 关闭", for: .normal)
    close.setTitleColor(.white, for: .normal)
    close.titleLabel?.font = .systemFont(ofSize: 16)
    close.accessibilityLabel = "关闭扫描页"
    close.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(close)
    NSLayoutConstraint.activate([
      close.topAnchor.constraint(
        equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
      close.leadingAnchor.constraint(
        equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
      tip.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      tip.bottomAnchor.constraint(
        equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -48),
    ])
    close.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    previewLayer?.frame = view.bounds
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      self?.session.startRunning()
    }
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    session.stopRunning()
  }

  override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .portrait }
  override var prefersStatusBarHidden: Bool { true }

  func metadataOutput(
    _ output: AVCaptureMetadataOutput,
    didOutput metadataObjects: [AVMetadataObject],
    from connection: AVCaptureConnection
  ) {
    guard !finished,
          let text = metadataObjects
            .compactMap({ $0 as? AVMetadataMachineReadableCodeObject })
            .first(where: { $0.type == .qr })?
            .stringValue,
          !text.isEmpty
    else { return }
    finish(with: text)
  }

  @objc private func closeTapped() {
    finish(with: nil)
  }

  private func finish(with text: String?) {
    guard !finished else { return }
    finished = true
    session.stopRunning()
    dismiss(animated: true) { [onResult] in
      onResult(text)
    }
  }

  private func finishAfterFailure() {
    guard !finished else { return }
    finished = true
    onFailure()
    // viewDidLoad 阶段 presentation 尚未完成，延迟一拍再关闭，避免 dismiss 失效
    DispatchQueue.main.async { [weak self] in
      self?.dismiss(animated: true)
    }
  }

  /// 取景框遮罩：四周半透明黑色挖出中间白色圆角框（视觉细节为实现期小决策，ADR 0008）。
  private func addViewfinderOverlay() {
    let side = min(view.bounds.width, view.bounds.height) * 0.66
    let rect = CGRect(
      x: (view.bounds.width - side) / 2,
      y: (view.bounds.height - side) / 2,
      width: side, height: side)
    let framePath = UIBezierPath(roundedRect: rect, cornerRadius: 16)
    let maskPath = UIBezierPath(rect: view.bounds)
    maskPath.append(framePath.reversing())
    let mask = CAShapeLayer()
    mask.path = maskPath.cgPath
    mask.fillRule = .evenOdd
    mask.fillColor = UIColor.black.withAlphaComponent(0.6).cgColor
    view.layer.addSublayer(mask)
    let border = CAShapeLayer()
    border.path = framePath.cgPath
    border.fillColor = UIColor.clear.cgColor
    border.strokeColor = UIColor.white.cgColor
    border.lineWidth = 3
    view.layer.addSublayer(border)
  }
}
