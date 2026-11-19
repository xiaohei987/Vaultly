import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/desktop_env.dart';
import 'state/providers.dart';
import 'theme/app_theme.dart';
import 'widgets/lock_gate.dart';

/// 应用根组件：主题 + 生命周期自动锁定。
///
/// 自动锁定语义（features/0001 / features/0008 桌面适配）：
/// - 移动端：切后台（paused）开始计时，回前台（resumed）判定超时锁定；
/// - 桌面端：paused 几乎不触发，以「窗口失焦 / 最小化」视同离开计时，
///   重新聚焦时判定；另起前台空闲计时器——应用内无任何交互超过设定时长
///   同样触发。`autoLockMinutes` 取值语义不变（0 = 立即锁定）。
class VaultlyApp extends ConsumerStatefulWidget {
  const VaultlyApp({super.key});

  @override
  ConsumerState<VaultlyApp> createState() => _VaultlyAppState();
}

class _VaultlyAppState extends ConsumerState<VaultlyApp>
    with WidgetsBindingObserver {
  DateTime? _pausedAt;

  /// 桌面前台空闲计时器（无任何交互超过设定时长锁定）。
  Timer? _desktopIdleTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (DesktopEnv.isDesktop) {
      _restartDesktopIdleTimer();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (DesktopEnv.isDesktop) {
      _desktopIdleTimer?.cancel();
    }
    super.dispose();
  }

  void _restartDesktopIdleTimer() {
    if (!mounted) {
      return;
    }
    _desktopIdleTimer?.cancel();
    final minutes = ref.read(autoLockMinutesProvider).value ?? 5;
    if (minutes <= 0) {
      return;
    }
    _desktopIdleTimer = Timer(Duration(minutes: minutes), () {
      if (!mounted) {
        return;
      }
      if (ref.read(sessionProvider).phase == AppPhase.unlocked) {
        ref.read(sessionProvider.notifier).lock();
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(ref.read(lanSyncControllerProvider.notifier).refreshNetwork());
    }
    // 自动锁定：退到后台超过设定时长即锁定（features/0001 安全能力）。
    // 设为 0 表示「切后台立即锁定」。
    if (state == AppLifecycleState.paused) {
      _desktopIdleTimer?.cancel();
      final minutes = ref.read(autoLockMinutesProvider).value ?? 5;
      if (minutes <= 0) {
        ref.read(sessionProvider.notifier).lock();
        _pausedAt = null;
        return;
      }
      _pausedAt = DateTime.now();
    } else if (state == AppLifecycleState.resumed ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden) {
      // 桌面生命周期：inactive = 失焦 / 最小化（视同离开），resumed =
      // 重新聚焦（判定超时）。移动端 hidden/inactive 不参与锁定判定。
      _handleAwayOrReturn(state);
    }
  }

  void _handleAwayOrReturn(AppLifecycleState state) {
    if (DesktopEnv.isDesktop) {
      if (state == AppLifecycleState.inactive) {
        // 失焦 / 最小化：停止空闲计时，按「离开」语义开始计时。
        _desktopIdleTimer?.cancel();
        final minutes = ref.read(autoLockMinutesProvider).value ?? 5;
        if (minutes <= 0) {
          if (ref.read(sessionProvider).phase == AppPhase.unlocked) {
            ref.read(sessionProvider.notifier).lock();
          }
          _pausedAt = null;
          return;
        }
        _pausedAt ??= DateTime.now();
        return;
      }
      if (state == AppLifecycleState.resumed) {
        // 重新聚焦：判定离开时长是否超限，恢复空闲计时。
        final awayAt = _pausedAt;
        _pausedAt = null;
        _restartDesktopIdleTimer();
        if (awayAt == null) {
          return;
        }
        if (ref.read(sessionProvider).phase != AppPhase.unlocked) {
          return;
        }
        final minutes = ref.read(autoLockMinutesProvider).value ?? 5;
        final elapsed = DateTime.now().difference(awayAt);
        if (elapsed > Duration(minutes: minutes)) {
          ref.read(sessionProvider.notifier).lock();
        }
        return;
      }
      return;
    }
    // 移动端原有语义：resumed 回前台判定。
    if (state != AppLifecycleState.resumed) {
      return;
    }
    final pausedAt = _pausedAt;
    _pausedAt = null;
    if (pausedAt == null) {
      return;
    }
    final sessionState = ref.read(sessionProvider);
    if (sessionState.phase != AppPhase.unlocked) {
      return;
    }
    final minutes = ref.read(autoLockMinutesProvider).value ?? 5;
    if (minutes <= 0) {
      return;
    }
    final elapsed = DateTime.now().difference(pausedAt);
    if (elapsed > Duration(minutes: minutes)) {
      ref.read(sessionProvider.notifier).lock();
    }
  }

  @override
  Widget build(BuildContext context) {
    final themeMode = ref.watch(themeModeProvider);
    return MaterialApp(
      title: 'Vaultly',
      debugShowCheckedModeBanner: false,
      navigatorKey: appNavigatorKey,
      theme: VaultlyTheme.light(),
      darkTheme: VaultlyTheme.dark(),
      themeMode: themeMode,
      home: DesktopEnv.isDesktop
          ? _DesktopIdleListener(
              onActivity: _restartDesktopIdleTimer,
              child: const LockGate(),
            )
          : const LockGate(),
    );
  }
}

/// 桌面前台空闲监听：以 Listener / KeyboardListener 捕获根子树内全部
/// 指针 / 键盘事件，任意交互回调 [onActivity]（据此重置空闲计时）。
class _DesktopIdleListener extends StatefulWidget {
  const _DesktopIdleListener({required this.onActivity, required this.child});

  final VoidCallback onActivity;
  final Widget child;

  @override
  State<_DesktopIdleListener> createState() => _DesktopIdleListenerState();
}

class _DesktopIdleListenerState extends State<_DesktopIdleListener> {
  final _keyboardFocus = FocusNode(skipTraversal: true);

  @override
  void dispose() {
    _keyboardFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerDown: (_) => widget.onActivity(),
      onPointerMove: (_) => widget.onActivity(),
      onPointerHover: (_) => widget.onActivity(),
      onPointerSignal: (_) => widget.onActivity(),
      child: KeyboardListener(
        focusNode: _keyboardFocus,
        onKeyEvent: (_) => widget.onActivity(),
        autofocus: true,
        child: widget.child,
      ),
    );
  }
}
