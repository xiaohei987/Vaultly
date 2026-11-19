import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../core/desktop_env.dart';
import '../state/providers.dart';
import '../widgets/auth_shell.dart';
import '../widgets/error_banner.dart';

/// 解锁页：主密码（含登录二次验证门禁）或生物识别，桌面另有可信设备
/// 扫码解锁（ADR 0014 / features/0008）。
///
/// features/0006：
/// - 双通道前置——vault meta 已由会话 bootstrap 预载，首帧即可展示两种解锁方式；
/// - 进入锁定页自动调起一次系统生物识别，取消 / 失败静默回落主密码并聚焦输入框；
/// - 72 小时保活窗口超期时隐藏生物识别入口，输入框上方提示先输主密码。
///
/// ADR 0014：
/// - 主密码解锁返回 [TotpRequiredException] 时展示 TOTP 输入段，验证码
///   随主密码重提；连续失败退避期间倒计时禁用；
/// - 扫码解锁：展示二维码起一次性监听，手机授权成功即直接进入
///   （免主密码免 2FA）；受 72 小时保活约束。
class UnlockPage extends ConsumerStatefulWidget {
  const UnlockPage({super.key});

  @override
  ConsumerState<UnlockPage> createState() => _UnlockPageState();
}

class _UnlockPageState extends ConsumerState<UnlockPage> {
  final _passwordController = TextEditingController();
  final _passwordFocus = FocusNode();
  final _totpController = TextEditingController();
  final _totpFocus = FocusNode();
  bool _obscure = true;
  bool _busy = false;

  /// 两段式进行中（主密码已验证、等待 TOTP，ADR 0014）。
  bool _totpStage = false;

  /// TOTP 退避截止时刻（展示倒计时并禁用按钮）。
  DateTime? _backoffUntil;
  Timer? _backoffTicker;

  /// 扫码解锁会话进行中（展示二维码等待手机授权）。
  bool _scanUnlocking = false;
  TrustedDeviceInvitation? _scanInvite;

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
    _totpController.dispose();
    _totpFocus.dispose();
    _backoffTicker?.cancel();
    unawaited(_scanInvite?.listener.cancel());
    super.dispose();
  }

  void _startBackoffCountdown(int remainingMs) {
    _backoffTicker?.cancel();
    setState(() => _backoffUntil =
        DateTime.now().add(Duration(milliseconds: remainingMs)));
    _backoffTicker = Timer.periodic(const Duration(milliseconds: 500), (t) {
      if (!mounted) {
        t.cancel();
        return;
      }
      if (_backoffRemainingMs() <= 0) {
        t.cancel();
        if (mounted) {
          setState(() => _backoffUntil = null);
        }
      } else {
        setState(() {});
      }
    });
  }

  int _backoffRemainingMs() {
    final until = _backoffUntil;
    if (until == null) {
      return 0;
    }
    final remaining = until.difference(DateTime.now()).inMilliseconds;
    return remaining > 0 ? remaining : 0;
  }

  Future<void> _unlockWithPassword() async {
    if (_backoffRemainingMs() > 0) {
      return;
    }
    setState(() => _busy = true);
    try {
      await ref.read(sessionProvider.notifier).unlockWithPassword(
            _passwordController.text,
            totpCode: _totpStage ? _totpController.text : null,
          );
    } on Object {
      // 错误经 SessionController 状态呈现（下方统一读取 error）。
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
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

  /// 桌面扫码解锁（ADR 0014）：起一次性监听并展示二维码，等待手机授权。
  Future<void> _unlockWithScan() async {
    if (_busy || _scanUnlocking) {
      return;
    }
    setState(() {
      _busy = true;
      _scanUnlocking = true;
    });
    try {
      final invite =
          await ref.read(sessionProvider.notifier).beginTrustedDeviceUnlock();
      if (!mounted) {
        await invite.listener.cancel();
        return;
      }
      setState(() => _scanInvite = invite);
      final ok = await invite.listener.done;
      if (!ok && mounted) {
        ref.read(sessionProvider.notifier).setTransientError('扫码解锁未完成');
      }
    } on Object catch (e) {
      if (mounted) {
        ref.read(sessionProvider.notifier).setTransientError(e.toString());
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _scanUnlocking = false;
          _scanInvite = null;
        });
      }
    }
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
    final sessionState = ref.watch(sessionProvider);
    final biometricEnabled = session?.meta?.biometricEnabled ?? false;
    final trustedDeviceEnabled = session?.meta?.trustedDeviceEnabled ?? false;
    // 生物识别按钮：库已启用 + 设备可用 + 保活窗口内才展示（features/0006）。
    final showBiometric = biometricEnabled &&
        gate.value?.biometricAvailable == true &&
        gate.value?.keepAliveExpired == false;
    final keepAliveExpired = gate.value?.keepAliveExpired ?? false;
    final showScanUnlock = DesktopEnv.isDesktop &&
        trustedDeviceEnabled &&
        !keepAliveExpired;
    final error = sessionState.error;
    final backoffMs = _backoffRemainingMs();
    final theme = Theme.of(context);

    // 两段式状态机：主密码错误重置回单段；TotpRequired 进入 TOTP 段。
    if (_totpStage && !sessionState.awaitingTotp) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _totpStage) {
          setState(() {
            _totpStage = false;
            _totpController.clear();
          });
        }
      });
    } else if (!_totpStage && sessionState.awaitingTotp) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_totpStage) {
          setState(() => _totpStage = true);
          _totpFocus.requestFocus();
        }
      });
    }
    if (sessionState.totpBackoffMs > 0 && _backoffUntil == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _startBackoffCountdown(sessionState.totpBackoffMs);
        }
      });
    }

    return AuthShell(
      title: 'Vaultly 已锁定',
      subtitle: _totpStage
          ? '输入验证器当前验证码'
          : '输入主密码解锁，或使用生物识别快速验证',
      children: [
        if (keepAliveExpired && !_totpStage) ...[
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
          enabled: !_totpStage,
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
        if (_totpStage) ...[
          const SizedBox(height: 12),
          TextField(
            controller: _totpController,
            focusNode: _totpFocus,
            keyboardType: TextInputType.number,
            maxLength: 8,
            enableSuggestions: false,
            autocorrect: false,
            onSubmitted: (_) => _unlockWithPassword(),
            decoration: const InputDecoration(
              labelText: '登录二次验证码',
              counterText: '',
              helperText: '来自验证器（Google Authenticator 等）',
            ),
          ),
        ],
        if (error != null) ...[
          const SizedBox(height: 12),
          ErrorBanner(message: error),
        ],
        const SizedBox(height: 24),
        if (_scanUnlocking && _scanInvite != null) ...[
          // 扫码解锁：展示二维码等待手机授权（一次性会话）。
          Center(
            child: Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(16),
              ),
              child: QrImageView(
                data: _scanInvite!.uri,
                size: 200,
                backgroundColor: Colors.white,
              ),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            '用手机 Vaultly 扫码并确认授权，桌面将直接进入',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 12),
          OutlinedButton(
            onPressed: _busy ? null : () async {
              await _scanInvite?.listener.cancel();
              if (mounted) {
                setState(() {
                  _scanUnlocking = false;
                  _scanInvite = null;
                });
              }
            },
            child: const Text('取消扫码'),
          ),
        ] else ...[
          FilledButton(
            onPressed: (_busy || backoffMs > 0) ? null : _unlockWithPassword,
            child: Text(
              _busy
                  ? '正在解锁…'
                  : backoffMs > 0
                      ? '请等待 ${(backoffMs / 1000).ceil()} 秒后重试'
                      : _totpStage
                          ? '验证并解锁'
                          : '解锁',
            ),
          ),
          if (showBiometric && !_totpStage) ...[
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: _busy ? null : _unlockWithBiometrics,
              icon: const Icon(Icons.fingerprint),
              label: const Text('使用生物识别解锁'),
            ),
          ],
          if (showScanUnlock && !_totpStage) ...[
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: _busy ? null : _unlockWithScan,
              icon: const Icon(Icons.qr_code_scanner),
              label: const Text('手机扫码解锁'),
            ),
          ],
        ],
      ],
    );
  }
}
