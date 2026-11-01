import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../state/providers.dart';
import '../../widgets/empty_state.dart';

/// 标签管理：新建 / 删除（删除时条目关联随之消失）。
class TagsPage extends ConsumerStatefulWidget {
  const TagsPage({super.key});

  @override
  ConsumerState<TagsPage> createState() => _TagsPageState();
}

class _TagsPageState extends ConsumerState<TagsPage> {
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
        final tags = (snapshot.data ?? repo.snapshot).tags;
        return Scaffold(
          appBar: AppBar(title: const Text('标签管理')),
          floatingActionButton: FloatingActionButton(
            onPressed: () => _create(repo),
            child: const Icon(Icons.add),
          ),
          body: tags.isEmpty
              ? const EmptyState(
                  icon: Icons.label_outline_rounded,
                  title: '暂无标签',
                  message: '创建标签，方便在账号列表快速筛选',
                )
              : ListView.builder(
                  itemCount: tags.length,
                  itemBuilder: (context, i) {
                    final tag = tags[i];
                    return ListTile(
                      leading: const Icon(Icons.label_outline),
                      title: Text(tag.name),
                      trailing: IconButton(
                        icon: const Icon(Icons.delete_outline),
                        onPressed: () async {
                          await repo.deleteTag(tag.id);
                        },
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
        title: const Text('新建标签'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(labelText: '标签名'),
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
    await repo.createTag(name);
  }
}
