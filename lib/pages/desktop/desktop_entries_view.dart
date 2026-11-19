import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/vault_models.dart';
import '../../state/providers.dart';
import '../../theme/desktop_tokens.dart';
import '../../widgets/brand_avatar.dart';
import '../../services/qr_export_service.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/password_prompt_dialog.dart';
import '../qr/qr_export_page.dart';
import 'entry_detail_panel.dart';
import 'entry_edit_dialog.dart';

/// 桌面条目视图（features/0009）：中栏列表（320px）+ 右栏详情面板。
///
/// 列表列顶部常驻搜索（承接 Ctrl+F 聚焦），行内密度紧凑、悬浮高亮与
/// 选中指示；回收站视图行尾提供恢复 / 彻底删除动作（迁移自手机版
/// TrashPage 语义），底部动作按钮在回收站视图切换为「清空回收站」。
class DesktopEntriesView extends ConsumerStatefulWidget {
  const DesktopEntriesView({super.key, required this.searchFocusNode});

  /// 由桌面壳持有，Ctrl+F 聚焦全局搜索框。
  final FocusNode searchFocusNode;

  @override
  ConsumerState<DesktopEntriesView> createState() => _DesktopEntriesViewState();
}

class _DesktopEntriesViewState extends ConsumerState<DesktopEntriesView> {
  final _searchController = TextEditingController();
  final _listScrollController = ScrollController();

  @override
  void dispose() {
    _searchController.dispose();
    _listScrollController.dispose();
    super.dispose();
  }

  /// 选中条目在当前过滤列表中的可视位置跟随（键盘 ↑↓ 导航）。
  void _revealSelected(List<AccountEntry> entries) {
    final selectedId = ref.read(selectedEntryIdProvider);
    if (selectedId == null || !_listScrollController.hasClients) {
      return;
    }
    final index = entries.indexWhere((e) => e.id == selectedId);
    if (index < 0) {
      return;
    }
    final target = DesktopTokens.rowHeight * index;
    final viewport = _listScrollController.position.viewportDimension;
    final offset = _listScrollController.offset;
    if (target < offset) {
      _listScrollController.animateTo(
        target,
        duration: DesktopTokens.transition,
        curve: Curves.easeOutCubic,
      );
    } else if (target + DesktopTokens.rowHeight > offset + viewport) {
      _listScrollController.animateTo(
        target + DesktopTokens.rowHeight - viewport,
        duration: DesktopTokens.transition,
        curve: Curves.easeOutCubic,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final session = ref.watch(vaultSessionProvider).value;
    final repo = session?.repository;
    if (repo == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final filter = ref.watch(entryFilterProvider);
    final selectedId = ref.watch(selectedEntryIdProvider);
    final detector = ref.watch(weakPasswordDetectorProvider);
    return StreamBuilder<VaultSnapshot>(
      stream: repo.stream,
      initialData: repo.snapshot,
      builder: (context, snapshot) {
        final data = snapshot.data ?? repo.snapshot;
        final entries = repo.filteredEntries(filter);
        final categoryName = {for (final c in data.categories) c.id: c.name};
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            _revealSelected(entries);
          }
        });
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              width: DesktopTokens.listColumnWidth,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // 列表顶部常驻工具条：搜索主位 + 二维码导出入口
                  // （新增按钮在列底部，锁定在侧栏工具区）。
                  SizedBox(
                    height: DesktopTokens.toolbarHeight,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
                      child: Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _searchController,
                              focusNode: widget.searchFocusNode,
                              onChanged: (kw) => ref
                                  .read(entryFilterProvider.notifier)
                                  .update(filter.copyWith(keyword: kw)),
                              style: const TextStyle(fontSize: 14),
                              decoration: const InputDecoration(
                                hintText: '搜索名称 / 账号 / 平台 / 备注',
                                prefixIcon: Icon(Icons.search, size: 20),
                                contentPadding: EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 0,
                                ),
                                isDense: true,
                              ),
                            ),
                          ),
                          IconButton(
                            tooltip: '二维码导出全部账号',
                            icon: const Icon(Icons.qr_code_2, size: 22),
                            onPressed: _startQrExport,
                          ),
                        ],
                      ),
                    ),
                  ),
                  Expanded(
                    child: entries.isEmpty
                        ? EmptyState(
                            icon: filter.trash
                                ? Icons.delete_outline_rounded
                                : Icons.key_rounded,
                            title: filter.trash ? '回收站为空' : '还没有账号条目',
                            message: filter.trash
                                ? '删除的条目会在这里保留，可随时恢复'
                                : '添加第一个账号，数据全部加密存储在本机',
                            actionLabel: filter.trash ? null : '新增账号',
                            onAction: filter.trash
                                ? null
                                : () => EntryEditDialog.show(context),
                          )
                        : ListView.builder(
                            controller: _listScrollController,
                            itemCount: entries.length,
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            itemBuilder: (context, i) {
                              final entry = entries[i];
                              final weak = detector.evaluate(entry.password);
                              final reused = entry.password.isNotEmpty &&
                                  repo.reuseCount(entry.id, entry.password) > 1;
                              return _DesktopEntryRow(
                                entry: entry,
                                categoryName:
                                    categoryName[entry.categoryId] ?? '未分类',
                                isWeak: weak.isWeak,
                                isReused: reused,
                                selected: entry.id == selectedId,
                                onTap: () => ref
                                    .read(selectedEntryIdProvider.notifier)
                                    .select(entry.id),
                                onRestore: () => repo.restore(entry.id),
                                onPurge: () => _confirmPurge(repo, entry),
                              );
                            },
                          ),
                  ),
                  // 底部主操作：新增账号（强调色）；回收站视图为清空。
                  Padding(
                    padding: const EdgeInsets.all(12),
                    child: filter.trash && entries.isNotEmpty
                        ? OutlinedButton.icon(
                            icon: const Icon(Icons.delete_sweep_outlined,
                                size: 20),
                            label: const Text('清空回收站'),
                            onPressed: () => _confirmEmptyTrash(repo, entries),
                          )
                        : FilledButton.icon(
                            icon: const Icon(Icons.add, size: 20),
                            label: const Text('新增账号'),
                            onPressed: () => EntryEditDialog.show(context),
                          ),
                  ),
                ],
              ),
            ),
            const VerticalDivider(width: 1),
            const Expanded(child: EntryDetailPanel()),
          ],
        );
      },
    );
  }

  /// 二维码导出（features/0005）：主密码确认 → 建立导出会话 → 容量预检
  /// → 全屏展示页。桌面屏幕展示二维码，由移动端扫码接收。
  Future<void> _startQrExport() async {
    final session = ref.read(vaultSessionProvider).value;
    final repo = session?.repository;
    if (session == null || repo == null || !repo.isUnlocked) {
      return;
    }
    if (repo.filteredEntries(const EntryFilter()).isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('暂无可导出的账号条目')),
      );
      return;
    }
    final exportSession = QrExportSession();
    final password = await PasswordPromptDialog.show(
      context,
      title: '输入主密码以生成二维码',
      submitLabel: '生成二维码',
      hint: '将把全部账号（含密码与 TOTP）加密编码为一张二维码，'
          '供另一台设备扫码导入。',
      onSubmit: (pw) async {
        final verified = await session.verifyMasterPassword(pw);
        if (!verified) {
          return '主密码错误';
        }
        await exportSession.establish(pw);
        try {
          await exportSession
              .buildUri(repo.filteredEntries(const EntryFilter()));
        } on QrExportCapacityException {
          exportSession.destroy();
          return '账号数据超出单码容量，请使用备份文件导出'
              '（设置 → 导出加密备份）';
        }
        return null;
      },
    );
    if (password == null) {
      // 取消或校验失败：销毁可能已建立的会话派生值。
      exportSession.destroy();
      return;
    }
    if (!mounted) {
      exportSession.destroy();
      return;
    }
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => QrExportPage(session: exportSession),
      ),
    );
  }

  Future<void> _confirmPurge(VaultRepository repo, AccountEntry entry) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('彻底删除？'),
        content: Text(
          '「${entry.name}」将被永久删除（含密码历史），此操作不可撤销。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
            ),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('永久删除'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await repo.purge(entry.id);
      if (ref.read(selectedEntryIdProvider) == entry.id) {
        ref.read(selectedEntryIdProvider.notifier).select(null);
      }
    }
  }

  Future<void> _confirmEmptyTrash(
    VaultRepository repo,
    List<AccountEntry> entries,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('清空回收站？'),
        content: Text('共 ${entries.length} 条将被永久删除，此操作不可撤销。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
            ),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('永久删除'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      for (final entry in entries) {
        await repo.purge(entry.id);
      }
      ref.read(selectedEntryIdProvider.notifier).select(null);
    }
  }
}

/// 桌面紧凑列表行：品牌头像 + 名称 + 账号副文本 + 角标（弱密码 / 复用 /
/// TOTP / 收藏）。悬浮高亮 + 选中态（背景 + 左侧强调色指示条）；回收站
/// 视图行尾为恢复 / 彻底删除动作。
class _DesktopEntryRow extends StatefulWidget {
  const _DesktopEntryRow({
    required this.entry,
    required this.categoryName,
    required this.isWeak,
    required this.isReused,
    required this.selected,
    required this.onTap,
    this.onRestore,
    this.onPurge,
  });

  final AccountEntry entry;
  final String categoryName;
  final bool isWeak;
  final bool isReused;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback? onRestore;
  final VoidCallback? onPurge;

  @override
  State<_DesktopEntryRow> createState() => _DesktopEntryRowState();
}

class _DesktopEntryRowState extends State<_DesktopEntryRow> {
  bool _hovering = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final entry = widget.entry;
    Color background = Colors.transparent;
    if (widget.selected) {
      background = DesktopTokens.selectedOverlay(scheme);
    } else if (_hovering) {
      background = DesktopTokens.hoverOverlay(scheme);
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: widget.onTap,
          onHover: (v) => setState(() => _hovering = v),
          child: AnimatedContainer(
            duration: DesktopTokens.transition,
            height: DesktopTokens.rowHeight,
            decoration: BoxDecoration(
              color: background,
              borderRadius: BorderRadius.circular(8),
            ),
            padding: EdgeInsets.only(
              left: widget.selected ? 2 : 5,
              right: 8,
            ),
            child: Row(
              children: [
                if (widget.selected)
                  Container(
                    width: DesktopTokens.selectedIndicatorWidth,
                    height: 20,
                    decoration: BoxDecoration(
                      color: scheme.primary,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  )
                else
                  const SizedBox(width: DesktopTokens.selectedIndicatorWidth),
                const SizedBox(width: 7),
                BrandAvatar(
                  brandSlug: entry.icon,
                  fallbackName: entry.name,
                  colorHex: entry.color,
                  size: 26,
                  cornerRadius: 8,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        entry.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: widget.selected
                              ? FontWeight.w600
                              : FontWeight.w500,
                        ),
                      ),
                      Text(
                        entry.account.isNotEmpty
                            ? entry.account
                            : widget.categoryName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                if (widget.isWeak)
                  Tooltip(
                    message: '弱密码',
                    child: Icon(
                      Icons.warning_amber_rounded,
                      color: scheme.error,
                      size: 16,
                    ),
                  ),
                if (widget.isReused)
                  Tooltip(
                    message: '密码重复使用',
                    child: Icon(
                      Icons.copy_all_rounded,
                      color: scheme.tertiary,
                      size: 16,
                    ),
                  ),
                if (entry.hasTotp)
                  Tooltip(
                    message: 'TOTP 动态验证码',
                    child: Icon(
                      Icons.timer_outlined,
                      color: scheme.primary,
                      size: 16,
                    ),
                  ),
                if (entry.favorite)
                  const Tooltip(
                    message: '已收藏',
                    child: Icon(Icons.star, size: 16),
                  ),
                // 回收站视图：行尾恢复 / 彻底删除（TrashPage 语义迁移）。
                if (widget.onRestore != null || widget.onPurge != null) ...[
                  const SizedBox(width: 4),
                  if (widget.onRestore != null)
                    IconButton(
                      tooltip: '恢复',
                      icon: const Icon(Icons.restore, size: 18),
                      visualDensity: VisualDensity.compact,
                      onPressed: widget.onRestore,
                    ),
                  if (widget.onPurge != null)
                    IconButton(
                      tooltip: '彻底删除',
                      icon: const Icon(Icons.delete_forever, size: 18),
                      visualDensity: VisualDensity.compact,
                      onPressed: widget.onPurge,
                    ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
