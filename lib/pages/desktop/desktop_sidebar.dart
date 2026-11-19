import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/vault_models.dart';
import '../../state/providers.dart';
import '../../theme/desktop_tokens.dart';
import 'desktop_nav_tile.dart';
import 'desktop_view.dart';

/// 桌面侧栏（features/0009）：品牌标识 + 分区导航，直接映射 EntryFilter
/// 字段，替代手机端 FilterChip 过滤条、底部导航与 AppBar 回收站入口。
///
/// 分区：导航区（全部 / 收藏 / 回收站）→ 分类 → 标签 → 工具区（局域网
/// 同步、设置，功能入口非过滤）。默认展开 220px，可折叠为 64px 图标条
/// （悬浮 tooltip 显示名称）。分类 / 标签保留新建入口，重命名 / 删除等
/// 管理动作在设置双栏（数据分区）承载。
class DesktopSidebar extends ConsumerWidget {
  const DesktopSidebar({
    super.key,
    required this.collapsed,
    required this.onToggle,
  });

  final bool collapsed;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final session = ref.watch(vaultSessionProvider).value;
    final repo = session?.repository;
    final data = repo?.snapshot;
    final filter = ref.watch(entryFilterProvider);
    final view = ref.watch(desktopViewProvider);

    final trashCount =
        repo?.filteredEntries(const EntryFilter(trash: true)).length ?? 0;

    return AnimatedContainer(
      duration: DesktopTokens.transition,
      curve: Curves.easeOutCubic,
      width: collapsed
          ? DesktopTokens.sidebarCollapsedWidth
          : DesktopTokens.sidebarExpandedWidth,
      color: scheme.surfaceContainerLow,
      child: collapsed
          ? _CollapsedSidebar(
              filter: filter,
              view: view,
              categories: data?.categories ?? const [],
              tags: data?.tags ?? const [],
              trashCount: trashCount,
              onToggle: onToggle,
            )
          : _ExpandedSidebar(
              filter: filter,
              view: view,
              data: data,
              trashCount: trashCount,
              onToggle: onToggle,
            ),
    );
  }
}

/// 展开态：品牌行 + 分区导航。
class _ExpandedSidebar extends ConsumerWidget {
  const _ExpandedSidebar({
    required this.filter,
    required this.view,
    required this.data,
    required this.trashCount,
    required this.onToggle,
  });

  final EntryFilter filter;
  final DesktopView view;
  final VaultSnapshot? data;
  final int trashCount;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final categories = data?.categories ?? const <Category>[];
    final tags = data?.tags ?? const <Tag>[];

    final inEntries = view == DesktopView.entries;
    final allActive =
        inEntries && !filter.favoritesOnly && !filter.trash &&
            filter.categoryId == null && filter.tagId == null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 品牌行：标识 + 名称 + 折叠按钮（工具栏折叠项的等价入口）。
        // 侧栏宽度过渡期间（64↔220）窄于 150px 时仅展示品牌标识，
        // 避免展开形态固有宽度在动画中途溢出。
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 8, 8),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final wide = constraints.maxWidth >= 150;
              return Row(
                children: [
                  Container(
                    width: 28,
                    height: 28,
                    decoration: BoxDecoration(
                      color: scheme.primaryContainer,
                      borderRadius: BorderRadius.circular(9),
                    ),
                    child: Icon(
                      Icons.lock_rounded,
                      size: 16,
                      color: scheme.onPrimaryContainer,
                    ),
                  ),
                  if (wide) ...[
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Vaultly',
                        style: theme.textTheme.titleMedium,
                      ),
                    ),
                    IconButton(
                      tooltip: '折叠侧栏',
                      icon: const Icon(Icons.chevron_left, size: 20),
                      onPressed: onToggle,
                    ),
                  ],
                ],
              );
            },
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
          child: Text(
            '导航',
            style: theme.textTheme.labelSmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ),
        DesktopNavItem(
          icon: Icons.key_outlined,
          label: '全部账号',
          selected: allActive,
          onTap: () => _applyFilter(ref, const EntryFilter()),
        ),
        DesktopNavItem(
          icon: Icons.star_outline,
          label: '收藏',
          selected: inEntries && filter.favoritesOnly,
          onTap: () => _applyFilter(
            ref,
            const EntryFilter(favoritesOnly: true),
          ),
        ),
        DesktopNavItem(
          icon: Icons.delete_outline,
          label: '回收站',
          selected: inEntries && filter.trash,
          count: trashCount,
          showCount: false,
          danger: true,
          onTap: () => _applyFilter(ref, const EntryFilter(trash: true)),
        ),
        const Divider(height: 16, indent: 16, endIndent: 16),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 8, 6),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '分类',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
              IconButton(
                tooltip: '新建分类',
                icon: const Icon(Icons.add, size: 18),
                visualDensity: VisualDensity.compact,
                onPressed: () => _createCategory(context, ref),
              ),
            ],
          ),
        ),
        Expanded(
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
        for (final category in categories)
          DesktopNavItem(
            icon: Icons.category_outlined,
            label: category.name,
            selected: inEntries && filter.categoryId == category.id,
            count: _categoryCount(category.id),
            onTap: () =>
                _applyFilter(ref, EntryFilter(categoryId: category.id)),
          ),
                const SizedBox(height: 8),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 8, 6),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          '标签',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: '新建标签',
                        icon: const Icon(Icons.add, size: 18),
                        visualDensity: VisualDensity.compact,
                        onPressed: () => _createTag(context, ref),
                      ),
                    ],
                  ),
                ),
                for (final tag in tags)
                  DesktopNavItem(
                    icon: Icons.label_outline,
                    label: tag.name,
                    selected: inEntries && filter.tagId == tag.id,
                    count: _tagCount(tag.id),
                    onTap: () => _applyFilter(ref, EntryFilter(tagId: tag.id)),
                  ),
              ],
            ),
          ),
        ),
        const Divider(height: 16, indent: 16, endIndent: 16),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
          child: Text(
            '工具',
            style: theme.textTheme.labelSmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ),
        DesktopNavItem(
          icon: Icons.lan_outlined,
          label: '局域网同步',
          selected: view == DesktopView.lanSync,
          showCount: false,
          onTap: () =>
              ref.read(desktopViewProvider.notifier).show(DesktopView.lanSync),
        ),
        DesktopNavItem(
          icon: Icons.settings_outlined,
          label: '设置',
          selected: view == DesktopView.settings,
          showCount: false,
          onTap: () =>
              ref.read(desktopViewProvider.notifier).show(DesktopView.settings),
        ),
        DesktopNavItem(
          icon: Icons.lock_outline,
          label: '立即锁定',
          selected: false,
          showCount: false,
          onTap: () => ref.read(sessionProvider.notifier).lock(),
        ),
        const SizedBox(height: 8),
      ],
    );
  }

  /// 分类条目计数（快照 entries 不含回收站，直接统计即可）。
  int _categoryCount(String categoryId) =>
      data?.entries.where((e) => e.categoryId == categoryId).length ?? 0;

  /// 标签条目计数。
  int _tagCount(String tagId) =>
      data?.entries.where((e) => e.tagIds.contains(tagId)).length ?? 0;

  /// 侧栏过滤即导航：切换过滤条件并回到条目视图（keyword 保留，
  /// 搜索框输入不因分区切换丢失）。
  void _applyFilter(WidgetRef ref, EntryFilter next) {
    ref.read(entryFilterProvider.notifier).update(
          next.copyWith(keyword: filter.keyword),
        );
    ref.read(desktopViewProvider.notifier).show(DesktopView.entries);
  }

  Future<void> _createCategory(BuildContext context, WidgetRef ref) async {
    final repo = ref.read(vaultSessionProvider).value?.repository;
    if (repo == null) {
      return;
    }
    final name = await _promptName(context, '新建分类', '分类名');
    if (name == null || name.isEmpty) {
      return;
    }
    try {
      await repo.createCategory(name);
    } on Object catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('创建分类失败：$e')));
      }
    }
  }

  Future<void> _createTag(BuildContext context, WidgetRef ref) async {
    final repo = ref.read(vaultSessionProvider).value?.repository;
    if (repo == null) {
      return;
    }
    final name = await _promptName(context, '新建标签', '标签名');
    if (name == null || name.isEmpty) {
      return;
    }
    try {
      await repo.createTag(name);
    } on Object catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('创建标签失败：$e')));
      }
    }
  }

  Future<String?> _promptName(
    BuildContext context,
    String title,
    String label,
  ) {
    final controller = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: InputDecoration(labelText: label),
          onSubmitted: (v) => Navigator.pop(dialogContext, v.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, controller.text.trim()),
            child: const Text('创建'),
          ),
        ],
      ),
    );
  }
}

/// 折叠态：64px 图标条（品牌标识 + 图标项，悬浮 tooltip 显示名称）。
class _CollapsedSidebar extends ConsumerWidget {
  const _CollapsedSidebar({
    required this.filter,
    required this.view,
    required this.categories,
    required this.tags,
    required this.trashCount,
    required this.onToggle,
  });

  final EntryFilter filter;
  final DesktopView view;
  final List<Category> categories;
  final List<Tag> tags;
  final int trashCount;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final inEntries = view == DesktopView.entries;
    final allActive = inEntries && !filter.favoritesOnly && !filter.trash &&
        filter.categoryId == null && filter.tagId == null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 12, bottom: 8),
          child: IconButton(
            tooltip: '展开侧栏',
            icon: Icon(
              Icons.lock_rounded,
              color: scheme.onPrimaryContainer,
            ),
            style: IconButton.styleFrom(
              backgroundColor: scheme.primaryContainer,
            ),
            onPressed: onToggle,
          ),
        ),
        DesktopNavItem(
          icon: Icons.key_outlined,
          label: '全部账号',
          selected: allActive,
          collapsed: true,
          onTap: () => _applyFilter(ref, const EntryFilter()),
        ),
        DesktopNavItem(
          icon: Icons.star_outline,
          label: '收藏',
          selected: inEntries && filter.favoritesOnly,
          collapsed: true,
          onTap: () => _applyFilter(ref, const EntryFilter(favoritesOnly: true)),
        ),
        DesktopNavItem(
          icon: Icons.delete_outline,
          label: '回收站',
          selected: inEntries && filter.trash,
          count: trashCount,
          showCount: false,
          danger: true,
          collapsed: true,
          onTap: () => _applyFilter(ref, const EntryFilter(trash: true)),
        ),
        const Divider(height: 16, indent: 12, endIndent: 12),
        Expanded(
          child: SingleChildScrollView(
            child: Column(
              children: [
                for (final category in categories)
                  DesktopNavItem(
                    icon: Icons.category_outlined,
                    label: category.name,
                    selected: inEntries && filter.categoryId == category.id,
                    collapsed: true,
                    onTap: () => _applyFilter(
                      ref,
                      EntryFilter(categoryId: category.id),
                    ),
                  ),
                const SizedBox(height: 4),
                for (final tag in tags)
                  DesktopNavItem(
                    icon: Icons.label_outline,
                    label: tag.name,
                    selected: inEntries && filter.tagId == tag.id,
                    collapsed: true,
                    onTap: () => _applyFilter(ref, EntryFilter(tagId: tag.id)),
                  ),
              ],
            ),
          ),
        ),
        const Divider(height: 16, indent: 12, endIndent: 12),
        DesktopNavItem(
          icon: Icons.lan_outlined,
          label: '局域网同步',
          selected: view == DesktopView.lanSync,
          collapsed: true,
          onTap: () =>
              ref.read(desktopViewProvider.notifier).show(DesktopView.lanSync),
        ),
        DesktopNavItem(
          icon: Icons.settings_outlined,
          label: '设置',
          selected: view == DesktopView.settings,
          collapsed: true,
          onTap: () =>
              ref.read(desktopViewProvider.notifier).show(DesktopView.settings),
        ),
        DesktopNavItem(
          icon: Icons.lock_outline,
          label: '立即锁定',
          selected: false,
          collapsed: true,
          onTap: () => ref.read(sessionProvider.notifier).lock(),
        ),
        const SizedBox(height: 8),
      ],
    );
  }

  void _applyFilter(WidgetRef ref, EntryFilter next) {
    ref.read(entryFilterProvider.notifier).update(
          next.copyWith(keyword: filter.keyword),
        );
    ref.read(desktopViewProvider.notifier).show(DesktopView.entries);
  }
}
