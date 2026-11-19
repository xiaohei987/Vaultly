import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/brands.dart';
import '../../models/vault_models.dart';
import '../../state/providers.dart';
import '../../widgets/brand_avatar.dart';
import '../../widgets/copy_helpers.dart';
import '../../widgets/totp_badge.dart';
import 'entry_edit_dialog.dart';

/// 桌面详情面板（features/0009）：承载与移动端 `EntryDetailPage` 等价的
/// 字段能力（分类 / 品牌 / 账号 / 密码 / TOTP / 标签 / 备注 / 密码历史 /
/// 弱密码与复用警示），交互按桌面重排：动作按钮头部化，敏感行复制按钮
/// 外显。未选中条目时显示居中空态占位。
class EntryDetailPanel extends ConsumerStatefulWidget {
  const EntryDetailPanel({super.key});

  @override
  ConsumerState<EntryDetailPanel> createState() => _EntryDetailPanelState();
}

class _EntryDetailPanelState extends ConsumerState<EntryDetailPanel> {
  bool _passwordVisible = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final selectedId = ref.watch(selectedEntryIdProvider);
    final repo = ref.watch(vaultSessionProvider).value?.repository;
    if (repo == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final entry = selectedId == null ? null : repo.entryById(selectedId);
    if (entry == null) {
      return _DetailPlaceholder(selectedGone: selectedId != null);
    }

    final data = repo.snapshot;
    final categoryName = data.categories
        .where((c) => c.id == entry.categoryId)
        .map((c) => c.name)
        .firstOrNull;
    final tagNames = data.tags
        .where((t) => entry.tagIds.contains(t.id))
        .map((t) => t.name)
        .toList();
    final weak = ref.watch(weakPasswordDetectorProvider).evaluate(entry.password);
    final reused =
        entry.password.isNotEmpty && repo.reuseCount(entry.id, entry.password) > 1;
    final history = repo.historyFor(entry.id);
    final brand = BrandCatalog.bySlug(entry.icon);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 头部：品牌头像 + 名称 + 账号；动作头部化（收藏 / 编辑 / 删除）。
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 12, 8),
          child: Row(
            children: [
              BrandAvatar(
                brandSlug: entry.icon,
                fallbackName: entry.name,
                colorHex: entry.color,
                size: 36,
                cornerRadius: 11,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      entry.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleLarge,
                    ),
                    if (entry.account.isNotEmpty)
                      Text(
                        entry.account,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
              ),
              IconButton(
                tooltip: entry.favorite ? '取消收藏' : '收藏',
                icon: Icon(entry.favorite ? Icons.star : Icons.star_border),
                onPressed: () => repo.upsertEntry(
                  entry.copyWith(favorite: !entry.favorite),
                  previous: entry,
                ),
              ),
              IconButton(
                tooltip: '编辑',
                icon: const Icon(Icons.edit_outlined),
                onPressed: () => EntryEditDialog.show(context, entryId: entry.id),
              ),
              IconButton(
                tooltip: '删除（进回收站）',
                icon: const Icon(Icons.delete_outline),
                onPressed: () => _softDelete(repo, entry),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
            children: [
              if (weak.isWeak || reused) _WarningBanner(weak: weak, reused: reused),
              if (entry.hasTotp) ...[
                // TOTP 是详情最高频操作：primaryContainer 大卡聚焦视觉，
                // 复制按钮由 TotpBadge 外显。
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
                const SizedBox(height: 4),
              ],
              _Row(
                label: '分类',
                value: categoryName ?? '未分类',
                onCopy: () => copyWithAutoClear(
                  context,
                  categoryName ?? '未分类',
                  label: '分类',
                ),
              ),
              if (brand != null) _Row(label: '品牌', value: brand.name),
              if (entry.account.isNotEmpty)
                _Row(
                  label: '账号',
                  value: entry.account,
                  onCopy: () => copyWithAutoClear(
                    context,
                    entry.account,
                    label: '账号',
                  ),
                ),
              if (entry.password.isNotEmpty)
                _Row(
                  label: '密码',
                  value: _passwordVisible ? entry.password : '•' * 12,
                  sensitive: true,
                  onCopy: () => copyWithAutoClear(
                    context,
                    entry.password,
                    label: '密码',
                  ),
                  trailing: IconButton(
                    tooltip: _passwordVisible ? '隐藏密码' : '显示密码',
                    icon: Icon(
                      _passwordVisible
                          ? Icons.visibility_off
                          : Icons.visibility,
                    ),
                    onPressed: () =>
                        setState(() => _passwordVisible = !_passwordVisible),
                  ),
                ),
              if (tagNames.isNotEmpty)
                _Row(label: '标签', value: tagNames.join('、')),
              if (entry.note.isNotEmpty)
                _Row(
                  label: '备注',
                  value: entry.note,
                  onCopy: () => copyWithAutoClear(context, entry.note, label: '备注'),
                ),
              if (history.isNotEmpty) ...[
                const SizedBox(height: 16),
                Text('密码历史（新 → 旧）', style: theme.textTheme.titleSmall),
                ...history.map(
                  (h) => ListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    title: const Text('••••••••••••'),
                    subtitle: Text(
                      DateTime.fromMillisecondsSinceEpoch(h.changedAt)
                          .toString()
                          .substring(0, 16),
                    ),
                    trailing: IconButton(
                      tooltip: '复制历史密码',
                      icon: const Icon(Icons.copy_all_rounded, size: 20),
                      onPressed: () => copyWithAutoClear(
                        context,
                        h.password,
                        label: '历史密码',
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  /// 软删除（进回收站）：确认后删除并清选中（详情回落空态，
  /// 侧栏回收站计数 +1）。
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
      ref.read(selectedEntryIdProvider.notifier).select(null);
    }
  }
}

/// 未选中 / 条目已消失时的空态占位（品牌图形 + 引导文案）。
class _DetailPlaceholder extends StatelessWidget {
  const _DetailPlaceholder({required this.selectedGone});

  /// true：此前选中过但条目已不存在（被删除 / 恢复）；false：从未选中。
  final bool selectedGone;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 88,
            height: 88,
            decoration: BoxDecoration(
              color: scheme.primaryContainer,
              borderRadius: BorderRadius.circular(88 * 0.3),
            ),
            child: Icon(
              Icons.lock_rounded,
              size: 40,
              color: scheme.onPrimaryContainer,
            ),
          ),
          const SizedBox(height: 16),
          Text(
            '在左侧选择一个账号查看详情',
            style: theme.textTheme.titleMedium?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            selectedGone ? '该条目已不在当前列表中' : 'Ctrl+F 搜索 · Ctrl+N 新增账号',
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

/// 弱密码 / 复用警示条（与移动端语义一致）。
class _WarningBanner extends StatelessWidget {
  const _WarningBanner({required this.weak, required this.reused});

  final WeakPasswordResult weak;
  final bool reused;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final messages = [
      if (weak.isWeak) '弱密码：${weak.reasons.join('；')}',
      if (reused) '该密码被多个条目重复使用',
    ];
    return Card(
      color: scheme.errorContainer,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            Icon(Icons.warning_amber_rounded, color: scheme.onErrorContainer),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                messages.join('\n'),
                style: TextStyle(color: scheme.onErrorContainer),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 详情字段行：label + 值 + 外显复制按钮（+ 可选 trailing 动作）。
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
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          SizedBox(
            width: 48,
            child: Text(
              label,
              style: theme.textTheme.labelMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: SelectableText(
              value,
              style: sensitive
                  ? const TextStyle(letterSpacing: 2, fontSize: 14)
                  : theme.textTheme.bodyMedium,
            ),
          ),
          if (onCopy != null)
            IconButton(
              tooltip: '复制$label',
              icon: const Icon(Icons.copy_all_rounded, size: 18),
              onPressed: onCopy,
            ),
          ?trailing,
        ],
      ),
    );
  }
}
