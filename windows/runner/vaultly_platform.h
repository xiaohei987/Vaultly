#ifndef RUNNER_VAULTLY_PLATFORM_H_
#define RUNNER_VAULTLY_PLATFORM_H_

#include <flutter/flutter_engine.h>

namespace vaultly {

// 注册 `vaultly/platform` 方法通道的 Windows 原生实现（interfaces/0002 桌面列）。
//
// 实现 8 个通道方法：getAppDataDir / secureWrite / secureRead / secureDelete
// （DPAPI 按当前用户作用域包裹后落应用数据目录文件，ADR 0013 约束二）、
// authenticate / isBiometricAvailable（Windows Hello）、pickFile / saveFile
// （系统文件对话框）。
// shareFile / scanQrCode / openAppSettings 桌面不实现（NotImplemented →
// Dart 侧 MissingPluginException，调用方页面层已按桌面环境隐藏入口）。
void RegisterVaultlyPlatform(flutter::FlutterEngine* engine);

}  // namespace vaultly

#endif  // RUNNER_VAULTLY_PLATFORM_H_
