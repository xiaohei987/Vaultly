import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../state/providers.dart';
import '../widgets/auth_shell.dart';
import '../widgets/error_banner.dart';
import '../widgets/strength_meter.dart';
import 'backup/backup_restore_page.dart';

/// 首次使用引导：创建主密码（ADR 0006：明确告知无找回）或从备份恢复。
class OnboardingPage extends ConsumerStatefulWidget {
  const OnboardingPage({super.key});

  @override
  ConsumerState<OnboardingPage> createState() => _OnboardingPageState();
}

class _OnboardingPageState extends ConsumerState<OnboardingPage> {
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

  Future<void> _create() async {
    final password = _passwordController.text;
    final validation = VaultSession.validateMasterPassword(password);
    if (validation != null) {
      setState(() => _error = validation);
      return;
    }
    if (password != _confirmController.text) {
      setState(() => _error = '两次输入的主密码不一致');
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('确认创建账号库'),
        content: const Text(
          '主密码用于加密全部数据，遗忘主密码且无备份时数据不可恢复，'
          '且 Vaultly 不提供任何找回方式。\n\n'
          '请牢记主密码，并在创建后立即在「设置 → 备份与恢复」完成首次加密备份。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('我已知晓，创建'),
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
    final ok = await ref.read(sessionProvider.notifier).createVault(password);
    if (!mounted) {
      return;
    }
    setState(() => _busy = false);
    if (!ok) {
      setState(() => _error = '创建失败，请重试');
    }
  }

  @override
  Widget build(BuildContext context) {
    return AuthShell(
      title: '欢迎使用 Vaultly',
      subtitle: '本地优先 · 加密存储 · 无主密码找回\n'
          '遗忘主密码且无备份时数据不可恢复',
      children: [
        TextField(
          controller: _passwordController,
          obscureText: _obscure,
          enableSuggestions: false,
          autocorrect: false,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            labelText: '主密码（至少 8 位）',
            suffixIcon: IconButton(
              icon: Icon(
                _obscure ? Icons.visibility_off : Icons.visibility,
              ),
              onPressed: () => setState(() => _obscure = !_obscure),
            ),
          ),
        ),
        StrengthMeter(password: _passwordController.text),
        const SizedBox(height: 16),
        TextField(
          controller: _confirmController,
          obscureText: _obscure,
          enableSuggestions: false,
          autocorrect: false,
          decoration: const InputDecoration(
            labelText: '再次输入主密码',
          ),
        ),
        if (_error != null) ...[
          const SizedBox(height: 12),
          ErrorBanner(message: _error!),
        ],
        const SizedBox(height: 24),
        FilledButton(
          onPressed: _busy ? null : _create,
          child: Text(_busy ? '正在创建…' : '创建账号库'),
        ),
        const SizedBox(height: 12),
        // features/0002：首次启动检测到无库时提供备份恢复入口。
        OutlinedButton.icon(
          onPressed: _busy
              ? null
              : () async {
                  await Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const BackupRestorePage(
                        initialSetup: true,
                      ),
                    ),
                  );
                },
          icon: const Icon(Icons.restore_outlined),
          label: const Text('从加密备份恢复'),
        ),
      ],
    );
  }
}
