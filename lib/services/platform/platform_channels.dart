import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';

/// 平台通道门面（Android / iOS 原生实现在 runner 工程内）。
///
/// 方法通道 `vaultly/platform`：
/// - getAppDataDir：应用私有数据目录（Android filesDir / iOS App Support）
/// - secureWrite / secureRead / secureDelete：RK 等机密存取
///   （Android Keystore 加密存储；iOS Keychain，开启生物识别时绑定
///   biometryCurrentSet 访问控制，见 ADR 0005）
/// - authenticate：生物识别认证（Android BiometricPrompt / iOS LAContext）
/// - pickFile：系统文件选择器（返回文件名与字节，base64）
/// - saveFile：系统保存对话框并写入用户选择的位置
/// - shareFile：系统分享面板
/// - scanQrCode：二维码扫码（原生全屏扫描页，features/0004）
/// - openAppSettings：打开系统应用设置页（相机权限被拒后的引导入口）
class PlatformGateway {
  static const MethodChannel _channel = MethodChannel('vaultly/platform');

  Future<String> getAppDataDir() async {
    final dir = await _channel.invokeMethod<String>('getAppDataDir');
    if (dir == null || dir.isEmpty) {
      throw PlatformException(code: 'no_dir', message: '无法获取应用数据目录');
    }
    return dir;
  }

  Future<void> secureWrite(String key, List<int> bytes) async {
    await _channel.invokeMethod<void>('secureWrite', {
      'key': key,
      'value': base64Encode(bytes),
    });
  }

  Future<Uint8List?> secureRead(String key) async {
    final value = await _channel.invokeMethod<String>('secureRead', {'key': key});
    if (value == null) {
      return null;
    }
    return base64Decode(value);
  }

  Future<void> secureDelete(String key) async {
    await _channel.invokeMethod<void>('secureDelete', {'key': key});
  }

  /// 返回 true 表示认证通过；用户取消或不可用返回 false。
  Future<bool> authenticate({required String reason}) async {
    try {
      return await _channel.invokeMethod<bool>(
            'authenticate',
            {'reason': reason},
          ) ??
          false;
    } on PlatformException {
      return false;
    }
  }

  /// 设备是否具备可用的生物识别硬件与已录入凭据。
  Future<bool> isBiometricAvailable() async {
    try {
      return await _channel.invokeMethod<bool>('isBiometricAvailable') ?? false;
    } on PlatformException {
      return false;
    }
  }

  /// 选择文件。返回 [PickedFile]；用户取消返回 null。
  Future<PickedFile?> pickFile({List<String> extensions = const []}) async {
    final result = await _channel
        .invokeMethod<Map<Object?, Object?>>('pickFile', {
      'extensions': extensions,
    });
    if (result == null) {
      return null;
    }
    return PickedFile(
      name: result['name'] as String? ?? '',
      bytes: base64Decode(result['data'] as String),
    );
  }

  /// 保存文件到用户选择的位置（系统保存对话框）。返回是否成功。
  Future<bool> saveFile({
    required String fileName,
    required List<int> bytes,
    String mime = 'application/octet-stream',
  }) async {
    try {
      return await _channel.invokeMethod<bool>('saveFile', {
            'fileName': fileName,
            'mime': mime,
            'data': base64Encode(bytes),
          }) ??
          false;
    } on PlatformException {
      return false;
    }
  }

  /// 通过系统分享面板分享文件。
  Future<bool> shareFile({
    required String fileName,
    required List<int> bytes,
    String mime = 'application/octet-stream',
  }) async {
    try {
      return await _channel.invokeMethod<bool>('shareFile', {
            'fileName': fileName,
            'mime': mime,
            'data': base64Encode(bytes),
          }) ??
          false;
    } on PlatformException {
      return false;
    }
  }

  /// 扫描二维码（features/0004）。返回识别文本；用户取消返回 null，
  /// 与 pickFile 语义对齐。相机权限被拒抛
  /// PlatformException(code: 'camera_permission_denied')，扫码失败抛
  /// PlatformException(code: 'scan_failed')。
  Future<String?> scanQrCode() => _channel.invokeMethod<String>('scanQrCode');

  /// 打开系统的应用设置页（相机权限被拒后引导用户开启）。返回是否成功。
  Future<bool> openAppSettings() async {
    try {
      return await _channel.invokeMethod<bool>('openAppSettings') ?? false;
    } on PlatformException {
      return false;
    }
  }
}

class PickedFile {
  const PickedFile({required this.name, required this.bytes});

  final String name;
  final Uint8List bytes;
}
