import 'package:flutter/material.dart';

/// 桌面密度 token（features/0009 / ADR 0015）：与移动端主题独立的
/// 命名空间，仅桌面壳消费。尺寸 / 时长为常量；交互态颜色走 Material 3
/// 语义色（由 [ColorScheme] 派生），页面禁止硬编码色值的纪律不变。
abstract final class DesktopTokens {
  /// 侧栏展开宽度。
  static const double sidebarExpandedWidth = 220;

  /// 侧栏折叠宽度（图标条）。
  static const double sidebarCollapsedWidth = 64;

  /// 条目列表中栏宽度。
  static const double listColumnWidth = 320;

  /// 设置双栏左侧目录宽度。
  static const double settingsNavWidth = 200;

  /// 列表 / 侧栏紧凑行高（显著低于移动端 ListTile 基线）。
  static const double rowHeight = 44;

  /// 工具栏（列表顶部常驻条）高度。
  static const double toolbarHeight = 56;

  /// 选中条目左侧强调色指示条宽度。
  static const double selectedIndicatorWidth = 3;

  /// 统一过渡时长（悬浮 / 选中 / 展开 / 折叠，150–250ms 区间中值）。
  static const Duration transition = Duration(milliseconds: 200);

  /// 悬浮态底色（浅叠加，明暗主题均由 scheme 派生保证可辨）。
  static Color hoverOverlay(ColorScheme scheme) =>
      scheme.onSurface.withValues(alpha: 0.05);

  /// 选中态底色（容器色一档，配合左侧强调色指示条）。
  static Color selectedOverlay(ColorScheme scheme) =>
      scheme.secondaryContainer.withValues(alpha: 0.6);

  /// 焦点态底色（键盘焦点环之外的底色提示，比悬浮更深一档）。
  static Color focusOverlay(ColorScheme scheme) =>
      scheme.onSurface.withValues(alpha: 0.08);
}
