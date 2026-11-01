import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../state/providers.dart';
import '../widgets/empty_state.dart';
import '../widgets/entry_tile.dart';
import 'entry/entry_detail_page.dart';
import 'entry/entry_edit_page.dart';
import 'trash_page.dart';

/// 条目列表：搜索、分类/标签/收藏筛选、收藏置顶、回收站入口。
class EntriesPage extends ConsumerStatefulWidget {
  const EntriesPage({super.key});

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
              const PopupMenuItem<String?>(
                value: null,
                child: Text('全部分类'),
              ),
              ...data.categories.map(
                (c) => PopupMenuItem<String?>(value: c.id, child: Text(c.name)),
              ),
            ],
            onSelected: (id) => ref
                .read(entryFilterProvider.notifier)
                .update(filter.copyWith(categoryId: id, clearCategory: id == null)),
            child: Chip(
              avatar: const Icon(Icons.category, size: 18),
              label: Text(_categoryLabel(filter, data)),
            ),
          ),
          const SizedBox(width: 8),
          PopupMenuButton<String?>(
            tooltip: '按标签筛选',
            itemBuilder: (context) => [
              const PopupMenuItem<String?>(value: null, child: Text('全部标签')),
              ...data.tags.map(
                (t) => PopupMenuItem<String?>(value: t.id, child: Text(t.name)),
              ),
            ],
            onSelected: (id) => ref
                .read(entryFilterProvider.notifier)
                .update(filter.copyWith(tagId: id, clearTag: id == null)),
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
