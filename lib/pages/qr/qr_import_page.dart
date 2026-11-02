import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/ids.dart';
import '../../models/vault_models.dart';
import '../../services/qr_export_service.dart';
import '../../state/providers.dart';
import '../../widgets/password_prompt_dialog.dart';

/// 扫码导入全账号二维码（features/0005 接收侧）。
///
/// 流程：输入导出方主密码 → 本地派生 + 解密 → 有效期校验 →
/// 预览条目清单（数量 + 名称，密码不展开，重复条目提示知悉）→
/// 确认后批量新建导入。解密先于任何写入，失败不产生任何条目。
Future<void> startQrImportFlow(
  BuildContext context,
  WidgetRef ref,
  String uri,
) async {
  QrExportContent? decoded;
  final password = await PasswordPromptDialog.show(
    context,
    title: '输入导出方主密码',
    submitLabel: '解密二维码',
    hint: '该二维码由导出设备的 Vaultly 主密码加密，输入对应主密码解密。',
    onSubmit: (pw) async {
      try {
        decoded = await QrExportProtocol.decode(uri, pw);
        return null;
      } on QrExportExpiredException {
        return '二维码已过期或设备时间不同步，请校准设备系统时间后重试';
      } on QrExportPayloadException {
        return '主密码错误或二维码已损坏';
      }
    },
  );
  if (password == null || decoded == null || !context.mounted) {
    return;
  }
  await Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => QrImportPreviewPage(content: decoded!),
    ),
  );
}

/// 导入预览页：条目清单 + 重复提示 + 确认 / 取消。
class QrImportPreviewPage extends ConsumerStatefulWidget {
  const QrImportPreviewPage({super.key, required this.content});

  final QrExportContent content;

  @override
  ConsumerState<QrImportPreviewPage> createState() =>
      _QrImportPreviewPageState();
}

class _QrImportPreviewPageState extends ConsumerState<QrImportPreviewPage> {
  bool _busy = false;

  /// 与现有库同名同账号的条目下标集合（features/0005：仅提示知悉，
  /// 默认全部新建；策略见变更记录）。
  Set<int> _duplicateIndexes(VaultRepository repo) {
    final duplicates = <int>{};
    final entries = widget.content.entries;
    for (var i = 0; i < entries.length; i++) {
      if (repo.findDuplicates(
        name: entries[i].name,
        account: entries[i].account,
      ).isNotEmpty) {
        duplicates.add(i);
      }
    }
    return duplicates;
  }

  /// 确保「导入」分类存在并返回 id（与 CSV 导入同一归属惯例）。
  Future<String> _ensureImportCategoryId(VaultRepository repo) async {
    for (final c in repo.snapshot.categories) {
      if (c.name == BuiltInCategories.importCategoryName) {
        return c.id;
      }
    }
    final created = await repo.createCategory(
      BuiltInCategories.importCategoryName,
      builtIn: true,
    );
    return created.id;
  }

  Future<void> _confirmImport() async {
    final session = ref.read(vaultSessionProvider).value;
    final repo = session?.repository;
    if (repo == null || !repo.isUnlocked || _busy) {
      return;
    }
    setState(() => _busy = true);
    try {
      final categoryId = await _ensureImportCategoryId(repo);
      final now = DateTime.now().millisecondsSinceEpoch;
      final entries = widget.content.entries
          .map(
            (e) => AccountEntry(
              id: uuidV4(),
              categoryId: categoryId,
              name: e.name,
              account: e.account,
              password: e.password,
              totpSecret: e.totpSecret,
              totpAlgorithm: e.totpAlgorithm,
              totpDigits: e.totpDigits,
              totpPeriod: e.totpPeriod,
              note: e.note,
              icon: e.icon,
              color: e.color.isEmpty
                  ? EntryPalette.colorFor(e.name)
                  : e.color,
              favorite: e.favorite,
              createdAt: now,
              updatedAt: now,
            ),
          )
          .toList();
      final imported = await repo.addEntries(entries);
      if (!mounted) {
        return;
      }
      final messenger = ScaffoldMessenger.of(context);
      Navigator.of(context).pop();
      messenger.showSnackBar(
        SnackBar(content: Text('已导入 $imported 个账号，均已归入「导入」分类')),
      );
    } on Object catch (e) {
      if (mounted) {
        setState(() => _busy = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('导入失败：$e')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final session = ref.watch(vaultSessionProvider).value;
    final repo = session?.repository;
    if (repo == null) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    final entries = widget.content.entries;
    final duplicates = _duplicateIndexes(repo);
    return Scaffold(
      appBar: AppBar(title: const Text('导入预览')),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '二维码解密成功，共 ${entries.length} 个账号。'
                  '确认后将以新建条目导入当前账号库。',
                  style: theme.textTheme.bodyMedium,
                ),
                if (duplicates.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(
                    '其中 ${duplicates.length} 个与现有条目同名同账号，'
                    '默认仍全部新建，可导入后自行处理。',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.error,
                    ),
                  ),
                ],
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: entries.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        '二维码中没有账号条目',
                        style: theme.textTheme.bodyMedium,
                      ),
                    ),
                  )
                : ListView.builder(
                    itemCount: entries.length,
                    itemBuilder: (context, i) {
                      final entry = entries[i];
                      return ListTile(
                        leading: Icon(
                          entry.hasTotp
                              ? Icons.schedule_outlined
                              : Icons.key_outlined,
                          color: theme.colorScheme.primary,
                        ),
                        title: Text(
                          entry.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          entry.account.isEmpty ? '（无账号）' : entry.account,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: duplicates.contains(i)
                            ? Tooltip(
                                message: '与现有条目同名同账号',
                                child: Chip(
                                  label: const Text('重复'),
                                  labelStyle: TextStyle(
                                    fontSize: 11,
                                    color: theme.colorScheme.error,
                                  ),
                                  visualDensity: VisualDensity.compact,
                                ),
                              )
                            : (entry.hasTotp
                                ? const Tooltip(
                                    message: '包含 TOTP 密钥',
                                    child: Icon(Icons.verified_user_outlined,
                                        size: 18),
                                  )
                                : null),
                      );
                    },
                  ),
          ),
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              child: Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: _busy
                          ? null
                          : () => Navigator.of(context).pop(),
                      child: const Text('取消'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton(
                      onPressed: _busy || entries.isEmpty ? null : _confirmImport,
                      child: Text(_busy ? '导入中…' : '全部新建导入'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
