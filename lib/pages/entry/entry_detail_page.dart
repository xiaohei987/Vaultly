import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/brands.dart';
import '../../models/vault_models.dart';
import '../../state/providers.dart';
import '../../widgets/brand_avatar.dart';
import '../../widgets/copy_helpers.dart';
import '../../widgets/totp_badge.dart';
import 'entry_edit_page.dart';

/// 条目详情：查看 / 复制 / TOTP 动态码 / 密码历史 / 编辑 / 删除。
class EntryDetailPage extends ConsumerStatefulWidget {
  const EntryDetailPage({super.key, required this.entryId});

  final String entryId;

  @override
  ConsumerState<EntryDetailPage> createState() => _EntryDetailPageState();
}

class _EntryDetailPageState extends ConsumerState<EntryDetailPage> {
  bool _passwordVisible = false;

  VaultRepository? _repo() => ref.watch(vaultSessionProvider).value?.repository;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final repo = _repo();
    if (repo == null) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    final entry = repo.entryById(widget.entryId);
    if (entry == null) {
      return Scaffold(
        appBar: AppBar(),
        body: const Center(child: Text('条目不存在')),
      );
    }
    final data = repo.snapshot;
    final categoryName =
        data.categories.where((c) => c.id == entry.categoryId).map((c) => c.name).firstOrNull ??
            '未分类';
    final tagNames = data.tags
        .where((t) => entry.tagIds.contains(t.id))
        .map((t) => t.name)
        .toList();
    final weak = ref.watch(weakPasswordDetectorProvider).evaluate(entry.password);
    final reused =
        entry.password.isNotEmpty && repo.reuseCount(entry.id, entry.password) > 1;
    final history = repo.historyFor(entry.id);

    final brand = BrandCatalog.bySlug(entry.icon);
    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            BrandAvatar(
              brandSlug: entry.icon,
              fallbackName: entry.name,
              colorHex: entry.color,
              size: 32,
              cornerRadius: 10,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                entry.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: entry.favorite ? '取消收藏' : '收藏',
            icon: Icon(entry.favorite ? Icons.star : Icons.star_border),
            onPressed: () => repo.upsertEntry(entry.copyWith(favorite: !entry.favorite),
                previous: entry),
          ),
          IconButton(
            tooltip: '编辑',
            icon: const Icon(Icons.edit_outlined),
            onPressed: () async {
              await Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => EntryEditPage(entryId: entry.id),
                ),
              );
            },
          ),
          IconButton(
            tooltip: '删除（进回收站）',
            icon: const Icon(Icons.delete_outline),
            onPressed: () => _softDelete(repo, entry),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (weak.isWeak || reused)
            _WarningBanner(weak: weak, reused: reused),
          _Row(
            label: '分类',
            value: categoryName,
            onCopy: () => copyWithAutoClear(context, categoryName, label: '分类'),
          ),
          if (brand != null)
            _Row(label: '品牌', value: brand.name),
          if (entry.account.isNotEmpty)
            _Row(
              label: '账号',
              value: entry.account,
              onCopy: () => copyWithAutoClear(context, entry.account, label: '账号'),
            ),
          if (entry.password.isNotEmpty)
            _Row(
              label: '密码',
              value: _passwordVisible ? entry.password : '•' * 12,
              sensitive: true,
              onCopy: () => copyWithAutoClear(context, entry.password, label: '密码'),
              trailing: IconButton(
                icon: Icon(_passwordVisible ? Icons.visibility_off : Icons.visibility),
                onPressed: () => setState(() => _passwordVisible = !_passwordVisible),
              ),
            ),
          if (entry.hasTotp) ...[
            const SizedBox(height: 8),
            // TOTP 是详情页最高频操作：primaryContainer 大卡聚焦视觉。
            Card(
              color: theme.colorScheme.primaryContainer,
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.timer_outlined,
                          size: 18,
                          color: theme.colorScheme.onPrimaryContainer,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          'TOTP 动态验证码',
                          style: theme.textTheme.titleSmall?.copyWith(
                            color: theme.colorScheme.onPrimaryContainer,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    TotpBadge(
                      secretBase32: entry.totpSecret,
                      algorithm: entry.totpAlgorithm,
                      digits: entry.totpDigits,
                      period: entry.totpPeriod,
                    ),
                  ],
                ),
              ),
            ),
          ],
          if (tagNames.isNotEmpty)
            _Row(
              label: '标签',
              value: tagNames.join('、'),
            ),
          if (entry.note.isNotEmpty)
            _Row(
              label: '备注',
              value: entry.note,
              onCopy: () => copyWithAutoClear(context, entry.note, label: '备注'),
            ),
          if (history.isNotEmpty) ...[
            const SizedBox(height: 16),
            Text('密码历史（新 → 旧）', style: Theme.of(context).textTheme.titleSmall),
            ...history.map(
              (h) => ListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: Text('•' * 12),
                subtitle: Text(
                  DateTime.fromMillisecondsSinceEpoch(h.changedAt)
                      .toString()
                      .substring(0, 16),
                ),
                trailing: IconButton(
                  tooltip: '复制历史密码',
                  icon: const Icon(Icons.copy_all_rounded, size: 20),
                  onPressed: () =>
                      copyWithAutoClear(context, h.password, label: '历史密码'),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _softDelete(VaultRepository repo, AccountEntry entry) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除条目？'),
        content: Text('「${entry.name}」将移入回收站，可在回收站恢复。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('移入回收站'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await repo.delete(entry.id);
      if (mounted) {
        Navigator.of(context).pop();
      }
    }
  }
}

class _WarningBanner extends StatelessWidget {
  const _WarningBanner({required this.weak, required this.reused});

  final WeakPasswordResult weak;
  final bool reused;

  @override
  Widget build(BuildContext context) {
    final messages = [
      if (weak.isWeak) '弱密码：${weak.reasons.join('；')}',
      if (reused) '该密码被多个条目重复使用',
    ];
    return Card(
      color: Theme.of(context).colorScheme.errorContainer,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            Icon(Icons.warning_amber_rounded,
                color: Theme.of(context).colorScheme.onErrorContainer),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                messages.join('\n'),
                style: TextStyle(color: Theme.of(context).colorScheme.onErrorContainer),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({
    required this.label,
    required this.value,
    this.onCopy,
    this.trailing,
    this.sensitive = false,
  });

  final String label;
  final String value;
  final VoidCallback? onCopy;
  final Widget? trailing;
  final bool sensitive;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: ListTile(
        title: Text(label, style: Theme.of(context).textTheme.labelMedium),
        subtitle: SelectableText(
          value,
          style: sensitive ? const TextStyle(letterSpacing: 2) : null,
        ),
        isThreeLine: value.length > 40,
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (onCopy != null)
              IconButton(
                tooltip: '复制$label',
                icon: const Icon(Icons.copy_all_rounded, size: 20),
                onPressed: onCopy,
              ),
            ?trailing,
          ],
        ),
      ),
    );
  }
}
