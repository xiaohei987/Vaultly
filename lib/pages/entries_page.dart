import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/qr_export_service.dart';
import '../state/providers.dart';
import '../widgets/empty_state.dart';
import '../widgets/entry_tile.dart';
import '../widgets/password_prompt_dialog.dart';
import 'entry/entry_detail_page.dart';
import 'entry/entry_edit_page.dart';
import 'qr/qr_export_page.dart';
import 'trash_page.dart';

/// 条目列表：搜索、分类/标签/收藏筛选、收藏置顶、回收站入口。
///
/// [onOpenEntry] 非空时（桌面宽屏双栏布局）条目点击回调替代整页导航，
/// 由宿主决定详情的呈现方式（features/0008）。
class EntriesPage extends ConsumerStatefulWidget {
  const EntriesPage({super.key, this.onOpenEntry});

  final ValueChanged<String>? onOpenEntry;

  @override
  ConsumerState<EntriesPage> createState() => _EntriesPageState();
}

class _EntriesPageState extends ConsumerState<EntriesPage> {
  final _searchController = TextEditingController();

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final session = ref.watch(vaultSessionProvider).value;
    final repo = session?.repository;
    if (repo == null) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    final filter = ref.watch(entryFilterProvider);
    final detector = ref.watch(weakPasswordDetectorProvider);
    return StreamBuilder<VaultSnapshot>(
      stream: repo.stream,
      initialData: repo.snapshot,
      builder: (context, snapshot) {
        final data = snapshot.data ?? repo.snapshot;
        final entries = repo.filteredEntries(filter);
        final categoryName = {for (final c in data.categories) c.id: c.name};
        return Scaffold(
          appBar: AppBar(
            title: filter.trash ? const Text('回收站') : const Text('Vaultly'),
            leading: IconButton(
              icon: const Icon(Icons.qr_code_2),
              tooltip: '二维码导出',
              onPressed: _startQrExport,
            ),
            actions: [
              IconButton(
                icon: const Icon(Icons.delete_outline),
                tooltip: '回收站',
                onPressed: () async {
                  await Navigator.of(context).push(
                    MaterialPageRoute<void>(builder: (_) => const TrashPage()),
                  );
                },
              ),
            ],
          ),
          floatingActionButton: FloatingActionButton(
            onPressed: () async {
              await Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => const EntryEditPage()),
              );
            },
            child: const Icon(Icons.add),
          ),
          body: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                child: TextField(
                  controller: _searchController,
                  onChanged: (kw) => ref
                      .read(entryFilterProvider.notifier)
                      .update(filter.copyWith(keyword: kw)),
                  decoration: InputDecoration(
                    hintText: '搜索名称 / 账号 / 平台 / 备注',
                    prefixIcon: const Icon(Icons.search),
                    suffixIcon: filter.keyword.isEmpty
                        ? null
                        : IconButton(
                            icon: const Icon(Icons.clear),
                            onPressed: () {
                              _searchController.clear();
                              ref
                                  .read(entryFilterProvider.notifier)
                                  .update(filter.copyWith(keyword: ''));
                            },
                          ),
                  ),
                ),
              ),
              if (!filter.trash) _buildFilterBar(context, data),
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
                        actionLabel:
                            filter.trash ? null : '添加账号',
                        onAction: filter.trash
                            ? null
                            : () async {
                                await Navigator.of(context).push(
                                  MaterialPageRoute<void>(
                                    builder: (_) => const EntryEditPage(),
                                  ),
                                );
                              },
                      )
                    : ListView.builder(
                        itemCount: entries.length,
                        itemBuilder: (context, i) {
                          final entry = entries[i];
                          final weak = detector.evaluate(entry.password);
                          final reused = entry.password.isNotEmpty &&
                              repo.reuseCount(entry.id, entry.password) > 1;
                          return EntryTile(
                            entry: entry,
                            categoryName:
                                categoryName[entry.categoryId] ?? '未分类',
                            isWeak: weak.isWeak,
                            isReused: reused,
                            onTap: () async {
                              if (widget.onOpenEntry != null) {
                                widget.onOpenEntry!(entry.id);
                                return;
                              }
                              await Navigator.of(context).push(
                                MaterialPageRoute<void>(
                                  builder: (_) =>
                                      EntryDetailPage(entryId: entry.id),
                                ),
                              );
                            },
                          );
                        },
                      ),
              ),
            ],
          ),
        );
      },
    );
  }

  /// 二维码导出（features/0005）：主密码确认（verifyMasterPassword，同
  /// features/0002 敏感操作惯例）→ 建立导出会话（Argon2id 派生，弹层
  /// busy 呈现）→ 容量预检 → 进入全屏展示页。会话生命周期由展示页管理。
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
          await exportSession.buildUri(repo.filteredEntries(const EntryFilter()));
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

  Widget _buildFilterBar(BuildContext context, VaultSnapshot data) {
    final filter = ref.watch(entryFilterProvider);
    return SizedBox(
      height: 56,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        children: [
          FilterChip(
            selected: filter.favoritesOnly,
            label: const Text('收藏'),
            avatar: const Icon(Icons.star, size: 18),
            onSelected: (v) => ref
                .read(entryFilterProvider.notifier)
                .update(filter.copyWith(favoritesOnly: v)),
          ),
          const SizedBox(width: 8),
          PopupMenuButton<String?>(
            tooltip: '按分类筛选',
            itemBuilder: (context) => [
              // 「全部」用空字符串作哨兵值：框架把 null 值菜单项按取消处理，
              // 不回调 onSelected，导致选了分类后无法切回全部。
              const PopupMenuItem<String?>(
                value: '',
                child: Text('全部分类'),
              ),
              ...data.categories.map(
                (c) => PopupMenuItem<String?>(value: c.id, child: Text(c.name)),
              ),
            ],
            onSelected: (id) {
              final clear = id == null || id.isEmpty;
              ref.read(entryFilterProvider.notifier).update(
                    clear
                        ? filter.copyWith(clearCategory: true)
                        : filter.copyWith(categoryId: id),
                  );
            },
            child: Chip(
              avatar: const Icon(Icons.category, size: 18),
              label: Text(_categoryLabel(filter, data)),
            ),
          ),
          const SizedBox(width: 8),
          PopupMenuButton<String?>(
            tooltip: '按标签筛选',
            itemBuilder: (context) => [
              const PopupMenuItem<String?>(value: '', child: Text('全部标签')),
              ...data.tags.map(
                (t) => PopupMenuItem<String?>(value: t.id, child: Text(t.name)),
              ),
            ],
            onSelected: (id) {
              final clear = id == null || id.isEmpty;
              ref.read(entryFilterProvider.notifier).update(
                    clear
                        ? filter.copyWith(clearTag: true)
                        : filter.copyWith(tagId: id),
                  );
            },
            child: Chip(
              avatar: const Icon(Icons.label_outline, size: 18),
              label: Text(_tagLabel(filter, data)),
            ),
          ),
        ],
      ),
    );
  }

  String _categoryLabel(EntryFilter filter, VaultSnapshot data) {
    if (filter.categoryId == null) {
      return '分类';
    }
    for (final c in data.categories) {
      if (c.id == filter.categoryId) {
        return c.name;
      }
    }
    return '分类';
  }

  String _tagLabel(EntryFilter filter, VaultSnapshot data) {
    if (filter.tagId == null) {
      return '标签';
    }
    for (final t in data.tags) {
      if (t.id == filter.tagId) {
        return t.name;
      }
    }
    return '标签';
  }
}
