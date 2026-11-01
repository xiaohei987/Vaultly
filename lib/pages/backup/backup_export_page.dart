import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../services/backup_service.dart';
import '../../state/providers.dart';
import '../../widgets/error_banner.dart';

/// 导出备份（features/0002）：输入主密码 → 生成 .vaultly → 系统分享。
class BackupExportPage extends ConsumerStatefulWidget {
  const BackupExportPage({super.key});

  @override
  ConsumerState<BackupExportPage> createState() => _BackupExportPageState();
}

class _BackupExportPageState extends ConsumerState<BackupExportPage> {
  final _passwordController = TextEditingController();
  bool _obscure = true;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _export() async {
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
      // 仅校验主密码（KDF 解包验证），不解锁、不重建仓库，
      // 避免替换会话中的仓库实例导致已订阅列表流失效（features/0002）。
      final verified = await session!.verifyMasterPassword(_passwordController.text);
      if (!verified) {
        setState(() => _error = '主密码错误');
        return;
      }
      final service = BackupService();
      final snapshot = service.snapshotFromRepository(repo);
      final bytes = await service.exportBackup(snapshot, _passwordController.text);
      final stamp = DateTime.now()
          .toIso8601String()
          .substring(0, 19)
          .replaceAll(':', '-');
      final fileName = 'vaultly-backup-$stamp${BackupService.fileExtension}';
      final platform = ref.read(platformGatewayProvider);
      final shared = await platform.saveFile(
        fileName: fileName,
        bytes: bytes,
        mime: 'application/x-vaultly-backup',
      );
      if (!shared) {
        // 保存对话框不可用时退回系统分享面板。
        await platform.shareFile(
          fileName: fileName,
          bytes: bytes,
          mime: 'application/x-vaultly-backup',
        );
      }
      final settings = ref.read(settingsProvider).value;
      if (settings != null) {
        settings.lastBackupAt = DateTime.now().millisecondsSinceEpoch;
        await settings.save();
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('备份已导出。请与主密码同等妥善保管备份文件。'),
          ),
        );
        Navigator.of(context).pop();
      }
    } on Object catch (e) {
      setState(() => _error = e.toString());
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('导出备份')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(
            '全库导出为单个加密备份文件（${BackupService.fileExtension}），'
            '包含全部条目、分类、标签、密码历史与 TOTP 配置。'
            '文件以主密码经 Argon2id 派生密钥加密，凭主密码可在任意设备恢复。',
            style: Theme.of(context).textTheme.bodyMedium,
          ),
          const SizedBox(height: 24),
          TextField(
            controller: _passwordController,
            obscureText: _obscure,
            enableSuggestions: false,
            autocorrect: false,
            decoration: InputDecoration(
              labelText: '主密码',
              suffixIcon: IconButton(
                icon: Icon(_obscure ? Icons.visibility_off : Icons.visibility),
                onPressed: () => setState(() => _obscure = !_obscure),
              ),
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            ErrorBanner(message: _error!),
          ],
          const SizedBox(height: 24),
          FilledButton(
            onPressed: _busy ? null : _export,
            child: Text(_busy ? '正在导出…' : '导出加密备份'),
          ),
          const SizedBox(height: 12),
          Text(
            '备份文件请与主密码同等妥善保管。',
            style: Theme.of(context).textTheme.bodySmall,
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }
}
