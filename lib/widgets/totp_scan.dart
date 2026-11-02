import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../state/providers.dart';

/// 扫码导入 TOTP 的共享入口流程（features/0004）。
///
/// 编辑页「扫码」按钮与主页底部导航中间「扫码」入口共用：调用原生扫描页，
/// 权限被拒时 SnackBar 提示并引导至系统设置，其他失败给出提示。
/// 返回识别文本；用户取消、失败或空文本返回 null，调用方据此决定后续动作。
Future<String?> scanTotpText(BuildContext context, WidgetRef ref) async {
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
  return text;
}
