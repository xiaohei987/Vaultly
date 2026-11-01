import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/vault_models.dart';
import '../state/providers.dart';
import '../widgets/empty_state.dart';
import '../widgets/entry_tile.dart';

/// 回收站：恢复 / 彻底删除（二次确认）/ 清空回收站。
class TrashPage extends ConsumerStatefulWidget {
  const TrashPage({super.key});

  @override
  ConsumerState<TrashPage> createState() => _TrashPageState();
}

class _TrashPageState extends ConsumerState<TrashPage> {
  VaultRepository? _repo() => ref.watch(vaultSessionProvider).value?.repository;

  @override
  Widget build(BuildContext context) {
    final repo = _repo();
    if (repo == null) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    return StreamBuilder<VaultSnapshot>(
      stream: repo.stream,
      initialData: repo.snapshot,
      builder: (context, snapshot) {
        final entries = repo.filteredEntries(const EntryFilter(trash: true));
        final categoryName = {
          for (final c in (snapshot.data ?? repo.snapshot).categories) c.id: c.name,
        };
        return Scaffold(
          appBar: AppBar(
            title: const Text('回收站'),
            actions: [
              if (entries.isNotEmpty)
                TextButton(
                  onPressed: () => _emptyTrash(repo, entries),
                  child: const Text('清空'),
                ),
            ],
          ),
          body: entries.isEmpty
              ? const EmptyState(
                  icon: Icons.delete_outline_rounded,
                  title: '回收站为空',
                  message: '删除的条目会在这里保留，可随时恢复',
                )
              : ListView.builder(
                  itemCount: entries.length,
                  itemBuilder: (context, i) {
                    final entry = entries[i];
                    return EntryTile(
                      entry: entry,
                      categoryName: categoryName[entry.categoryId] ?? '未分类',
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            tooltip: '恢复',
                            icon: const Icon(Icons.restore),
                            onPressed: () => repo.restore(entry.id),
                          ),
                          IconButton(
                            tooltip: '彻底删除',
                            icon: const Icon(Icons.delete_forever),
                            onPressed: () => _purge(repo, entry),
                          ),
                        ],
                      ),
                    );
                  },
                ),
        );
      },
    );
  }

  Future<void> _purge(VaultRepository repo, AccountEntry entry) async {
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
    }
  }

  Future<void> _emptyTrash(VaultRepository repo, List<AccountEntry> entries) async {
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
    }
  }
}
