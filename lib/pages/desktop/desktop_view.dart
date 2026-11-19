import 'package:flutter_riverpod/flutter_riverpod.dart';

/// 桌面主界面内容区视图（features/0009）：侧栏导航项决定当前内容。
/// 条目视图为默认（列表 + 详情）；局域网同步与设置为工具区整页切换。
enum DesktopView { entries, lanSync, settings }

/// 桌面内容区当前视图（侧栏工具区与设置页内「局域网同步」入口共用，
/// 替代移动端整页路由）。
class DesktopViewController extends Notifier<DesktopView> {
  @override
  DesktopView build() => DesktopView.entries;

  void show(DesktopView view) => state = view;
}

final desktopViewProvider =
    NotifierProvider<DesktopViewController, DesktopView>(
      DesktopViewController.new,
    );
