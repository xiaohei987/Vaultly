import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/vault_models.dart';
import '../../state/providers.dart';

/// 分类管理：预置分类不可删除；自定义分类无条目时可删除。
class CategoriesPage extends ConsumerStatefulWidget {
  const CategoriesPage({super.key});

  @override
  ConsumerState<CategoriesPage> createState() => _CategoriesPageState();
}

class _CategoriesPageState extends ConsumerState<CategoriesPage> {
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
        final categories = (snapshot.data ?? repo.snapshot).categories;
        final entryCounts = <String, int>{};
        for (final e in repo.filteredEntries(const EntryFilter())) {
          entryCounts[e.categoryId] = (entryCounts[e.categoryId] ?? 0) + 1;
        }
        for (final e in repo.filteredEntries(const EntryFilter(trash: true))) {
          entryCounts[e.categoryId] = (entryCounts[e.categoryId] ?? 0) + 1;
        }
        return Scaffold(
          appBar: AppBar(title: const Text('分类管理')),
          floatingActionButton: FloatingActionButton(
            onPressed: () => _create(repo),
            child: const Icon(Icons.add),
          ),
          body: ListView.builder(
            itemCount: categories.length,
            itemBuilder: (context, i) {
              final category = categories[i];
              return ListTile(
                leading: Icon(
                  category.builtIn ? Icons.category : Icons.category_outlined,
                ),
                title: Text(category.name),
                subtitle: Text(
                  category.builtIn ? '预置分类' : '自定义 · ${entryCounts[category.id] ?? 0} 条',
                ),
                trailing: category.builtIn
                    ? null
                    : IconButton(
                        icon: const Icon(Icons.delete_outline),
                        onPressed: () => _delete(repo, category),
                      ),
              );
            },
          ),
        );
      },
    );
  }

  Future<void> _create(VaultRepository repo) async {
    final controller = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('新建分类'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(labelText: '分类名'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text.trim()),
            child: const Text('创建'),
          ),
        ],
      ),
    );
    if (name == null || name.isEmpty) {
      return;
    }
    try {
      await repo.createCategory(name);
    } on Object catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('创建失败：$e')));
      }
    }
  }

  Future<void> _delete(VaultRepository repo, Category category) async {
    try {
      await repo.deleteCategory(category.id);
    } on Object catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.toString())));
      }
    }
  }
}
