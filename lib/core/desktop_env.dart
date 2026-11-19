import 'dart:io';

/// 桌面平台判定（features/0008）：扫码类 / 分享类入口隐藏、自动锁定
/// 生命周期语义、宽屏布局等桌面分支的唯一判定入口，业务层不散落
/// Platform.isWindows 判断。
class DesktopEnv {
  DesktopEnv._();

  /// 当前运行在桌面平台（Windows / macOS / Linux）。
  static bool get isDesktop =>
      Platform.isWindows || Platform.isMacOS || Platform.isLinux;

  /// Windows 首期平台（唯一具备 Hello / DPAPI 原生实现的平台）。
  static bool get isWindows => Platform.isWindows;
}
