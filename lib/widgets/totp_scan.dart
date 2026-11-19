import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../pages/device/device_auth_dialog.dart';
import '../pages/qr/qr_import_page.dart';
import '../services/qr_export_service.dart';
import '../services/trusted_device/trusted_device_protocol.dart';
import '../state/providers.dart';

/// 扫码共享入口 + 按前缀分流（features/0004 / features/0005 / ADR 0014）。
///
/// 底部导航「扫码」与条目编辑页「扫码」共用：调用原生扫描页，权限被拒时
/// SnackBar 提示并引导至系统设置，其他失败给出提示。识别文本按前缀分流：
/// - `vlyx://export/v1`：进入全账号二维码导入流程（本函数内完成导航），
///   返回 null；
/// - `vaultly://device/pair|unlock`：可信设备会话（ADR 0014）——弹出
///   授权确认框（本机认证 + 确认），返回 null；
/// - 形似 `vaultly://` 配对码但校验失败：SnackBar 明确提示配对码解析
///   失败，返回 null，不静默回落 TOTP 预填（changes/0037）；
/// - 其余文本（含 `otpauth://`）原样返回，由调用方走既有 TOTP 链路。
/// 用户取消、失败或空文本返回 null，调用方据此决定后续动作。
Future<String?> scanQrText(BuildContext context, WidgetRef ref) async {
  String? text;
  try {
    text = await ref.read(platformGatewayProvider).scanQrCode();
  } on PlatformException catch (e) {
    if (!context.mounted) {
      return null;
    }
    final messenger = ScaffoldMessenger.of(context);
    if (e.code == 'camera_permission_denied') {
      messenger.showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 5),
          content: const Text('相机权限被拒绝，请在系统设置中为 Vaultly 开启相机权限'),
          action: SnackBarAction(
            label: '去设置',
            onPressed: () =>
                ref.read(platformGatewayProvider).openAppSettings(),
          ),
        ),
      );
    } else {
      messenger.showSnackBar(
        SnackBar(content: Text('扫码失败：${e.message ?? '请重试'}')),
      );
    }
    return null;
  }
  if (text == null || text.isEmpty) {
    return null;
  }
  // 扫码分流（features/0005）：全账号导出码就地进入导入流程。
  if (QrExportProtocol.isExportUri(text)) {
    if (!context.mounted) {
      return null;
    }
    await startQrImportFlow(context, ref, text);
    return null;
  }
  // 扫码分流（ADR 0014）：可信设备配对 / 扫码解锁会话，就地完成授权。
  final deviceUri = TrustedDeviceProtocol.parseDeviceUri(text);
  if (deviceUri != null) {
    if (!context.mounted) {
      return null;
    }
    final ok = await DeviceAuthDialog.run(context, ref, deviceUri);
    if (!ok && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('未完成授权')),
      );
    }
    return null;
  }
  // 缺陷修复（changes/0037）：形似配对码但校验失败（识别截断 / 参数缺失）
  // 时给出明确提示，不再静默当作 TOTP 预填落新增条目页，避免掩盖配对失败。
  if (TrustedDeviceProtocol.looksLikeDeviceUri(text)) {
    if (!context.mounted) {
      return null;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        duration: Duration(seconds: 5),
        content: Text('配对码解析失败：二维码可能未识别完整，'
            '请对准桌面端「设置 → 登录安全 → 可信设备 → 配对」的配对码重新扫码'),
      ),
    );
    return null;
  }
  return text;
}
