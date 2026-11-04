import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../services/keepass/kdbx_import_service.dart';
import '../../state/providers.dart';
import '../../widgets/error_banner.dart';

/// 导入 KDBX（features/0007）：选择 .kdbx 文件 → 输入库密码 →
/// 解析预览（条目 / 分组计数）→ 确认合并。
///
/// 解析校验先于任何写入：库密码错误或文件损坏时导入失败并明确报错，
/// 现有库数据不受影响。合并语义见 KdbxImportService（Vaultly 中心副本）。
class KdbxImportPage extends ConsumerStatefulWidget {
  const KdbxImportPage({super.key});

  @override
  ConsumerState<KdbxImportPage> createState() => _KdbxImportPageState();
}

class _KdbxImportPageState extends ConsumerState<KdbxImportPage> {
  final _passwordController = TextEditingController();
  bool _obscure = true;
  bool _busy = false;
  String? _error;

  /// 已选文件字节与文件名。
  Uint8List? _fileBytes;
  String _fileName = '';

  /// 解析预览（密码校验通过后生成，确认合并前展示）。
  KdbxImportData? _preview;

  @override
  void dispose() {
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _pickFile() async {
    final platform = ref.read(platformGatewayProvider);
    final picked = await platform.pickFile(extensions: ['.kdbx']);
    if (picked == null) {
      return;
    }
    setState(() {
      _fileBytes = picked.bytes;
      _fileName = picked.name;
      _preview = null;
      _error = null;
    });
  }

  /// 解析预览：校验库密码与文件可读性，展示条目 / 分组计数。
  /// 失败不触碰库数据（解析校验先于任何写入）。
  Future<void> _parse() async {
    final bytes = _fileBytes;
    if (bytes == null) {
      setState(() => _error = '请先选择 .kdbx 文件');
      return;
    }
    if (_passwordController.text.isEmpty) {
      setState(() => _error = '请输入库密码');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final preview = await KdbxImportService().parse(
        bytes,
        _passwordController.text,
      );
      if (!mounted) {
        return;
      }
      setState(() => _preview = preview);
    } on KdbxImportException catch (e) {
      setState(() {
        _error = e.message;
        _preview = null;
      });
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  /// 确认合并：单事务写入当前库。
  Future<void> _merge() async {
    final preview = _preview;
    final repo = ref.read(vaultSessionProvider).value?.repository;
    if (preview == null || repo == null || !repo.isUnlocked) {
      setState(() => _error = '账号库未解锁');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final result = await KdbxImportService()
          .mergeInto(data: preview, repo: repo);
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '合并完成：新增 ${result.added} 条，更新 ${result.updated} 条，'
            '未变更 ${result.skipped} 条',
          ),
        ),
      );
      Navigator.of(context).pop();
    } on KdbxImportException catch (e) {
      setState(() => _error = e.message);
    } on Object catch (e) {
      setState(() => _error = '合并失败：$e');
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('导入 KDBX')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(
            '从 KeePass 生态的 .kdbx 文件合并导入当前库。'
            '相同条目（UUID 一致）按修改时间取新，KDBX 侧删除不影响 Vaultly。'
            '操作前建议先导出加密备份。',
            style: theme.textTheme.bodyMedium
                ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
          const SizedBox(height: 16),
          Card(
            child: ListTile(
              leading: const Icon(Icons.file_open_outlined),
              title: Text(_fileName.isEmpty ? '选择 .kdbx 文件' : _fileName),
              subtitle: _fileBytes == null
                  ? const Text('尚未选择文件')
                  : Text('${_fileBytes!.length} 字节'),
              trailing: const Icon(Icons.chevron_right),
              enabled: !_busy,
              onTap: _pickFile,
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _passwordController,
            obscureText: _obscure,
            enabled: !_busy && _fileBytes != null,
            decoration: InputDecoration(
              labelText: 'KeePass 库密码',
              suffixIcon: IconButton(
                icon: Icon(
                  _obscure
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined,
                ),
                onPressed: () => setState(() => _obscure = !_obscure),
              ),
            ),
          ),
          const SizedBox(height: 12),
          OutlinedButton(
            onPressed: _busy || _fileBytes == null ? null : _parse,
            child: const Text('解析预览'),
          ),
          if (_preview != null) ...[
            const SizedBox(height: 16),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '解析成功',
                      style: theme.textTheme.titleMedium,
                    ),
                    const SizedBox(height: 8),
                    Text('条目：${_preview!.entryCount} 条'),
                    Text('分组：${_preview!.groupCount} 个'),
                    Text('密码历史：${_preview!.historyCount} 条'),
                    const SizedBox(height: 8),
                    Text(
                      '确认后将合并进当前库：新条目直接加入，'
                      '已有条目仅在新修改时更新。',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: _busy ? null : _merge,
              child: _busy
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('确认合并'),
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: 12),
            ErrorBanner(message: _error!),
          ],
        ],
      ),
    );
  }
}
