import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../state/providers.dart';
import '../widgets/auth_shell.dart';
import '../widgets/error_banner.dart';

/// 解锁页：主密码或生物识别（生物识别不可用时自动回落主密码，ADR 0005）。
///
/// features/0006：
/// - 双通道前置——vault meta 已由会话 bootstrap 预载，首帧即可展示两种解锁方式；
/// - 进入锁定页自动调起一次系统生物识别，取消 / 失败静默回落主密码并聚焦输入框；
/// - 72 小时保活窗口超期时隐藏生物识别入口，输入框上方提示先输主密码。
class UnlockPage extends ConsumerStatefulWidget {
  const UnlockPage({super.key});

  @override
  ConsumerState<UnlockPage> createState() => _UnlockPageState();
}

class _UnlockPageState extends ConsumerState<UnlockPage> {
  final _passwordController = TextEditingController();
  final _passwordFocus = FocusNode();
  bool _obscure = true;
  bool _busy = false;

  /// 本次进入锁定页是否已尝试自动调起（只调一次，不循环重试）。
  bool _autoPromptAttempted = false;

  /// 自动调起前等待页面首帧稳定的时长（待定项决策：短暂延迟，
  /// 避免系统认证对话框与首帧绘制竞争；后台短暂切回不算重新进入）。
  static const Duration _autoPromptDelay = Duration(milliseconds: 300);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _autoPromptBiometrics();
    });
  }

  @override
  void dispose() {
    _passwordController.dispose();
    _passwordFocus.dispose();
    super.dispose();
  }

  Future<void> _unlockWithPassword() async {
    setState(() => _busy = true);
    await ref.read(sessionProvider.notifier).unlockWithPassword(
          _passwordController.text,
        );
    if (mounted) {
      setState(() => _busy = false);
    }
  }

  /// 生物识别解锁：取消 / 认证失败 / 设备不可用均静默回落（features/0006），
  /// 错误横幅由 SessionController 抑制；失败后焦点落主密码输入框。
  Future<void> _unlockWithBiometrics() async {
    setState(() => _busy = true);
    await ref.read(sessionProvider.notifier).unlockWithBiometrics();
    if (!mounted) {
      return;
    }
    setState(() => _busy = false);
    _passwordFocus.requestFocus();
  }

  /// 进入锁定页后按门控状态自动调起一次系统生物识别：
  /// 库已启用 + 设备可用 + 保活窗口内才调起；条件不满足静默停留在主密码页。
  Future<void> _autoPromptBiometrics() async {
    if (_autoPromptAttempted) {
      return;
    }
    _autoPromptAttempted = true;
    await Future<void>.delayed(_autoPromptDelay);
    if (!mounted || _busy) {
      return;
    }
    try {
      final session = await ref.read(vaultSessionProvider.future);
      final gate = await ref.read(unlockGateProvider.future);
      final eligible = (session.meta?.biometricEnabled ?? false) &&
          gate.biometricAvailable &&
          !gate.keepAliveExpired;
      if (!mounted || _busy || !eligible) {
        return;
      }
      await _unlockWithBiometrics();
    } on Object catch (_) {
      // 门控状态读取失败时静默停留在主密码输入。
    }
  }

  @override
  Widget build(BuildContext context) {
    final session = ref.watch(vaultSessionProvider).value;
    final gate = ref.watch(unlockGateProvider);
    final biometricEnabled = session?.meta?.biometricEnabled ?? false;
    // 生物识别按钮：库已启用 + 设备可用 + 保活窗口内才展示（features/0006）。
    final showBiometric = biometricEnabled &&
        gate.value?.biometricAvailable == true &&
        gate.value?.keepAliveExpired == false;
    final keepAliveExpired = gate.value?.keepAliveExpired ?? false;
    final error = ref.watch(sessionProvider).error;
    final theme = Theme.of(context);
    return AuthShell(
      title: 'Vaultly 已锁定',
      subtitle: '输入主密码解锁，或使用生物识别快速验证',
      children: [
        if (keepAliveExpired) ...[
          Text(
            '为防止忘记主密码，请先输入主密码解锁一次',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 12),
        ],
        TextField(
          controller: _passwordController,
          focusNode: _passwordFocus,
          obscureText: _obscure,
          enableSuggestions: false,
          autocorrect: false,
          onSubmitted: (_) => _unlockWithPassword(),
          decoration: InputDecoration(
            labelText: '主密码',
            suffixIcon: IconButton(
              icon: Icon(
                _obscure ? Icons.visibility_off : Icons.visibility,
              ),
              onPressed: () => setState(() => _obscure = !_obscure),
            ),
          ),
        ),
        if (error != null) ...[
          const SizedBox(height: 12),
          ErrorBanner(message: error),
        ],
        const SizedBox(height: 24),
        FilledButton(
          onPressed: _busy ? null : _unlockWithPassword,
          child: Text(_busy ? '正在解锁…' : '解锁'),
        ),
        if (showBiometric) ...[
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: _busy ? null : _unlockWithBiometrics,
            icon: const Icon(Icons.fingerprint),
            label: const Text('使用生物识别解锁'),
          ),
        ],
      ],
    );
  }
}
