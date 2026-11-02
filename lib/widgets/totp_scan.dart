import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../pages/qr/qr_import_page.dart';
import '../services/qr_export_service.dart';
import '../state/providers.dart';

/// 扫码共享入口 + 按前缀分流（features/0004 / features/0005）。
///
/// 底部导航「扫码」与条目编辑页「扫码」共用：调用原生扫描页，权限被拒时
/// SnackBar 提示并引导至系统设置，其他失败给出提示。识别文本按前缀分流：
/// - `vlyx://export/v1`：进入全账号二维码导入流程（本函数内完成导航），
///   返回 null；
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
  return text;
}
