import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../services/keepass/kdbx_export_service.dart';
import '../../state/providers.dart';
import '../../widgets/error_banner.dart';

/// 导出 KDBX（features/0007）：输入 KeePass 库密码（二次确认）→
/// 全库活动条目导出为 .kdbx → 系统分享 / 保存。
///
/// 库密码独立于 Vaultly 主密码，不自动复用、不在 Vaultly 侧存储；
/// 弱密码给出警示但不阻断（ADR 0011 库密码策略）。
class KdbxExportPage extends ConsumerStatefulWidget {
  const KdbxExportPage({super.key});

  @override
  ConsumerState<KdbxExportPage> createState() => _KdbxExportPageState();
}

class _KdbxExportPageState extends ConsumerState<KdbxExportPage> {
  final _passwordController = TextEditingController();
  final _confirmController = TextEditingController();
  bool _obscure = true;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _passwordController.dispose();
    _confirmController.dispose();
    super.dispose();
  }

  String? get _weakWarning {
    final detector = ref.read(weakPasswordDetectorProvider);
    final result = detector.evaluate(_passwordController.text);
    if (!result.isWeak) {
      return null;
    }
    return '库密码强度偏弱（${result.reasons.join('、')}），建议更换；可继续导出。';
  }

  Future<void> _export() async {
    final password = _passwordController.text;
    final error = _validate(password, _confirmController.text);
    if (error != null) {
      setState(() => _error = error);
      return;
    }
    final session = ref.read(vaultSessionProvider).value;
    final repo = session?.repository;
    if (repo == null || !repo.isUnlocked) {
      setState(() => _error = '账号库未解锁');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final data = repo.allData();
      final bytes = await KdbxExportService().exportKdbx(
        data: data,
        libraryPassword: password,
      );
      final stamp = DateTime.now()
          .toIso8601String()
          .substring(0, 19)
          .replaceAll(':', '-')
          .replaceAll(' ', 'T');
      final fileName =
          '${KdbxExportService.fileNamePrefix}-$stamp${KdbxExportService.fileExtension}';
      final platform = ref.read(platformGatewayProvider);
      final saved = await platform.saveFile(
        fileName: fileName,
        bytes: bytes,
        mime: 'application/x-keepass2',
      );
      if (!saved) {
        // 保存对话框不可用时退回系统分享面板。
        await platform.shareFile(
          fileName: fileName,
          bytes: bytes,
          mime: 'application/x-keepass2',
        );
      }
      if (!mounted) {
        return;
      }
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('导出完成'),
          content: const Text(
            '该文件由库密码保护，请与库密码一并妥善保管。'
            '遗忘库密码将无法打开导出的 .kdbx 文件。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('知道了'),
            ),
          ],
        ),
      );
      if (mounted) {
        Navigator.of(context).pop();
      }
    } on Object catch (e) {
      setState(() => _error = '导出失败：$e');
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  String? _validate(String password, String confirm) {
    if (password.isEmpty) {
      return '请输入 KeePass 库密码';
    }
    if (password != confirm) {
      return '两次输入不一致';
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final weakWarning = _passwordController.text.isEmpty ? null : _weakWarning;
    return Scaffold(
      appBar: AppBar(title: const Text('导出 KDBX')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(
            '全库活动条目导出为标准 .kdbx 文件（KDBX 4，Argon2id），'
            '可被 KeePassXC、KeePassium、Strongbox 等打开。'
            '回收站条目不导出。',
            style: theme.textTheme.bodyMedium
                ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _passwordController,
            obscureText: _obscure,
            autofocus: true,
            enabled: !_busy,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              labelText: 'KeePass 库密码（独立于主密码）',
              suffixIcon: IconButton(
                icon: Icon(
                  _obscure ? Icons.visibility_off_outlined : Icons.visibility_outlined,
                ),
                onPressed: () => setState(() => _obscure = !_obscure),
              ),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _confirmController,
            obscureText: _obscure,
            enabled: !_busy,
            decoration: const InputDecoration(labelText: '再次输入库密码'),
          ),
          if (weakWarning != null) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                Icon(
                  Icons.warning_amber_rounded,
                  size: 18,
                  color: theme.colorScheme.error,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    weakWarning,
                    style: theme.textTheme.bodySmall
                        ?.copyWith(color: theme.colorScheme.error),
                  ),
                ),
              ],
            ),
          ],
          const SizedBox(height: 12),
          Text(
            '库密码不会保存在 Vaultly 中，遗失后无法打开导出文件；'
            '导出文件与备份文件同等敏感，请勿经不受信任的渠道传输。',
            style: theme.textTheme.bodySmall
                ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
          const SizedBox(height: 24),
          FilledButton(
            onPressed: _busy ? null : _export,
            child: _busy
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Text('导出并分享'),
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            ErrorBanner(message: _error!),
          ],
        ],
      ),
    );
  }
}
