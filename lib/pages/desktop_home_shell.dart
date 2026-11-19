import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../state/providers.dart';
import '../theme/desktop_tokens.dart';
import 'desktop/desktop_entries_view.dart';
import 'desktop/desktop_settings_view.dart';
import 'desktop/desktop_sidebar.dart';
import 'desktop/desktop_view.dart';
import 'desktop/entry_edit_dialog.dart';
import 'keepass/lan_sync_page.dart';

/// 桌面主界面（features/0009 / ADR 0015 全量桌面化）：可折叠侧栏 +
/// 条目列表 + 详情面板的主从布局，过滤与导航由侧栏承载，替代手机
/// 过滤条与底部导航；工具区（局域网同步 / 设置）整页切换。
///
/// 应用内快捷键（features/0008 非目标不变，不注册系统级全局快捷键）：
/// Ctrl+F 聚焦搜索、Ctrl+N 新增账号、Ctrl+L 立即锁定、↑↓ 列表内移动
/// 选中（可视滚动跟随）、Enter 打开选中条目详情、Esc 清除选中回落
/// 空态。文本输入焦点内不劫持方向键（光标移动优先）。
///
/// 移动端竖屏页栈不受影响（本组件仅桌面分支装载）。
class DesktopHomeShell extends ConsumerStatefulWidget {
  const DesktopHomeShell({super.key});

  @override
  ConsumerState<DesktopHomeShell> createState() => _DesktopHomeShellState();
}

class _DesktopHomeShellState extends ConsumerState<DesktopHomeShell> {
  bool _sidebarCollapsed = false;
  final _searchFocusNode = FocusNode();
  final _shellFocusNode = FocusNode(skipTraversal: true);

  @override
  void initState() {
    super.initState();
    _shellFocusNode.requestFocus();
  }

  @override
  void dispose() {
    _searchFocusNode.dispose();
    _shellFocusNode.dispose();
    super.dispose();
  }

  /// 主焦点是否位于文本输入内（方向键 / Enter 交还输入框光标移动，
  /// 不触发列表导航）。
  bool _focusInEditableText() {
    final context = FocusManager.instance.primaryFocus?.context;
    if (context == null) {
      return false;
    }
    if (context.widget is EditableText) {
      return true;
    }
    var found = false;
    context.visitAncestorElements((element) {
      if (element.widget is EditableText) {
        found = true;
        return false;
      }
      return true;
    });
    return found;
  }

  void _focusSearch() {
    ref.read(desktopViewProvider.notifier).show(DesktopView.entries);
    _searchFocusNode.requestFocus();
  }

  Future<void> _openNewEntryDialog() async {
    await EntryEditDialog.show(context);
  }

  /// ↑↓ 列表内移动选中条目（无选中时从首 / 末进入；可视滚动跟随由
  /// 列表视图监听选中态实现）。
  void _moveSelection(int delta) {
    if (_focusInEditableText()) {
      return;
    }
    final repo = ref.read(vaultSessionProvider).value?.repository;
    if (repo == null) {
      return;
    }
    final entries = repo.filteredEntries(ref.read(entryFilterProvider));
    if (entries.isEmpty) {
      return;
    }
    final currentId = ref.read(selectedEntryIdProvider);
    final index = entries.indexWhere((e) => e.id == currentId);
    final int next;
    if (index == -1) {
      next = delta > 0 ? 0 : entries.length - 1;
    } else {
      next = (index + delta).clamp(0, entries.length - 1);
    }
    ref.read(selectedEntryIdProvider.notifier).select(entries[next].id);
  }

  /// Enter：打开选中条目详情（无选中时选中当前过滤列表第一条）。
  void _activateSelection() {
    if (_focusInEditableText()) {
      return;
    }
    if (ref.read(desktopViewProvider) != DesktopView.entries) {
      return;
    }
    if (ref.read(selectedEntryIdProvider) != null) {
      return;
    }
    _moveSelection(1);
  }

  /// Esc：关闭弹层由弹层自身处理；主界面清除选中（详情回落空态）。
  void _clearSelection() {
    if (_focusInEditableText()) {
      return;
    }
    if (ref.read(desktopViewProvider) != DesktopView.entries) {
      return;
    }
    ref.read(selectedEntryIdProvider.notifier).select(null);
  }

  @override
  Widget build(BuildContext context) {
    final view = ref.watch(desktopViewProvider);
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyF, control: true):
            _focusSearch,
        const SingleActivator(LogicalKeyboardKey.keyN, control: true):
            _openNewEntryDialog,
        const SingleActivator(LogicalKeyboardKey.keyL, control: true): () =>
            ref.read(sessionProvider.notifier).lock(),
        const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
            _moveSelection(-1),
        const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
            _moveSelection(1),
        const SingleActivator(LogicalKeyboardKey.enter): _activateSelection,
        const SingleActivator(LogicalKeyboardKey.escape): _clearSelection,
      },
      child: Focus(
        focusNode: _shellFocusNode,
        skipTraversal: true,
        child: Scaffold(
          body: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              DesktopSidebar(
                collapsed: _sidebarCollapsed,
                onToggle: () =>
                    setState(() => _sidebarCollapsed = !_sidebarCollapsed),
              ),
              const VerticalDivider(width: 1),
              Expanded(
                child: AnimatedSwitcher(
                  duration: DesktopTokens.transition,
                  child: KeyedSubtree(
                    key: ValueKey(view),
                    child: switch (view) {
                      DesktopView.entries => DesktopEntriesView(
                          searchFocusNode: _searchFocusNode,
                        ),
                      DesktopView.lanSync => const LanSyncBody(wide: true),
                      DesktopView.settings => const DesktopSettingsView(),
                    },
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
