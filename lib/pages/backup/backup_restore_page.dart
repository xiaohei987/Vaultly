import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/vault_models.dart';
import '../../services/backup_service.dart';
import '../../state/providers.dart';

/// 从备份恢复（features/0002）：选择文件 → 输入主密码 → 二次确认覆盖 → 恢复。
class BackupRestorePage extends ConsumerStatefulWidget {
  const BackupRestorePage({super.key});

  @override
  ConsumerState<BackupRestorePage> createState() => _BackupRestorePageState();
}

class _BackupRestorePageState extends ConsumerState<BackupRestorePage> {
  final _passwordController = TextEditingController();
  bool _obscure = true;
  bool _busy = false;
  String? _pickedName;
  List<int>? _pickedBytes;
  String? _error;

  @override
  void dispose() {
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _pick() async {
    final platform = ref.read(platformGatewayProvider);
    final picked = await platform.pickFile(
      extensions: ['vaultly', 'bin'],
    );
    if (picked == null) {
      return;
    }
    setState(() {
      _pickedName = picked.name;
      _pickedBytes = picked.bytes;
      _error = null;
    });
  }

  Future<void> _restore() async {
    final bytes = _pickedBytes;
    if (bytes == null) {
      setState(() => _error = '请先选择备份文件');
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('覆盖当前账号库？'),
        content: const Text(
          '恢复将使用备份内容覆盖当前库中的全部条目、分类、标签、'
          '密码历史与 TOTP 配置，且不可撤销。\n\n'
          '恢复完成后建议重新设置生物识别（生物识别绑定设备本地密钥，不随备份迁移）。',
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
            child: const Text('确认覆盖'),
          ),
        ],
      ),
    );
    if (confirmed != true) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final service = BackupService();
      // 先解密校验；失败则现有数据不受影响。
      final snapshot = await service.importBackup(
        Uint8List.fromList(bytes),
        _passwordController.text,
      );
      final state = service.snapshotToState(snapshot);
      final repo = ref.read(vaultSessionProvider).value!.repository!;
      await repo.replaceAll(state);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('恢复完成：共 ${state.entries.length} 条条目')),
        );
        Navigator.of(context).pop();
      }
    } on BackupException catch (e) {
      setState(() => _error = e.message);
    } on Object catch (e) {
      setState(() => _error = '恢复失败：$e');
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('从备份恢复')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(
            '选择 .vaultly 备份文件并输入该备份的主密码。'
            '恢复为整库覆盖，覆盖前需二次确认。',
            style: Theme.of(context).textTheme.bodyMedium,
          ),
          const SizedBox(height: 24),
          OutlinedButton.icon(
            onPressed: _busy ? null : _pick,
            icon: const Icon(Icons.folder_open),
            label: Text(_pickedName ?? '选择备份文件'),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _passwordController,
            obscureText: _obscure,
            enableSuggestions: false,
            autocorrect: false,
            decoration: InputDecoration(
              labelText: '该备份的主密码',
              suffixIcon: IconButton(
                icon: Icon(_obscure ? Icons.visibility_off : Icons.visibility),
                onPressed: () => setState(() => _obscure = !_obscure),
              ),
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ],
          const SizedBox(height: 24),
          FilledButton(
            onPressed: _busy ? null : _restore,
            child: Text(_busy ? '正在恢复…' : '恢复并覆盖当前库'),
          ),
        ],
      ),
    );
  }
}
