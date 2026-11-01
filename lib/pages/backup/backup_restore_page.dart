import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/vault_snapshot.dart';
import '../../services/backup_service.dart';
import '../../state/providers.dart';
import '../../widgets/error_banner.dart';

/// 从备份恢复（features/0002）：选择文件 → 输入主密码 → 解密校验
/// → 二次确认覆盖 → 恢复。
///
/// [initialSetup] 为 true 时用于首次启动无库场景：以备份的主密码建库后
/// 整库写入，完成即直接进入主界面。
class BackupRestorePage extends ConsumerStatefulWidget {
  const BackupRestorePage({super.key, this.initialSetup = false});

  final bool initialSetup;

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

  /// 第一步：解密校验（失败不影响现有数据），通过后进入二次确认。
  Future<void> _verify() async {
    final bytes = _pickedBytes;
    if (bytes == null) {
      setState(() => _error = '请先选择备份文件');
      return;
    }
    if (_passwordController.text.isEmpty) {
      setState(() => _error = '请输入该备份的主密码');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final service = BackupService();
      final snapshot = await service.importBackup(
        Uint8List.fromList(bytes),
        _passwordController.text,
      );
      if (!mounted) {
        return;
      }
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('覆盖当前账号库？'),
          content: Text(
            widget.initialSetup
                ? '将使用备份内容创建新的账号库（共 ${snapshot.entries.length} 条条目，'
                    '含分类、标签、密码历史与 TOTP 配置），主密码即该备份的主密码。'
                : '恢复将使用备份内容覆盖当前库中的全部条目、分类、标签、'
                    '密码历史与 TOTP 配置（共 ${snapshot.entries.length} 条条目），且不可撤销。\n\n'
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
      await _applyRestore(service, snapshot);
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

  /// 第二步：执行覆盖恢复。
  Future<void> _applyRestore(
    BackupService service,
    BackupSnapshot snapshot,
  ) async {
    final state = service.snapshotToState(snapshot);
    if (widget.initialSetup) {
      final ok = await ref
          .read(sessionProvider.notifier)
          .createVaultFromBackup(state, _passwordController.text);
      if (!ok) {
        setState(() => _error = '建库失败，请重试');
        return;
      }
      if (mounted) {
        // 会话已进入解锁态，回到根路由展示主界面。
        Navigator.of(context).popUntil((route) => route.isFirst);
      }
      return;
    }
    final repo = ref.read(vaultSessionProvider).value!.repository!;
    await repo.replaceAll(state);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('恢复完成：共 ${state.entries.length} 条条目')),
      );
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.initialSetup ? '从备份恢复（初始化）' : '从备份恢复'),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(
            widget.initialSetup
                ? '选择 .vaultly 备份文件并输入该备份的主密码，'
                    '将以此创建新的账号库并写入备份内容。'
                : '选择 .vaultly 备份文件并输入该备份的主密码。'
                    '恢复为整库覆盖，校验通过后需二次确认。',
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
            ErrorBanner(message: _error!),
          ],
          const SizedBox(height: 24),
          FilledButton(
            onPressed: _busy ? null : _verify,
            child: Text(_busy ? '正在校验与恢复…' : '校验并恢复'),
          ),
          if (_busy) ...[
            const SizedBox(height: 16),
            const LinearProgressIndicator(),
          ],
        ],
      ),
    );
  }
}
