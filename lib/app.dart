import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'state/providers.dart';
import 'theme/app_theme.dart';
import 'widgets/lock_gate.dart';

/// 应用根组件：主题 + 生命周期自动锁定。
class VaultlyApp extends ConsumerStatefulWidget {
  const VaultlyApp({super.key});

  @override
  ConsumerState<VaultlyApp> createState() => _VaultlyAppState();
}

class _VaultlyAppState extends ConsumerState<VaultlyApp> with WidgetsBindingObserver {
  DateTime? _pausedAt;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 自动锁定：退到后台超过设定时长即锁定（features/0001 安全能力）。
    // 设为 0 表示「切后台立即锁定」。
    if (state == AppLifecycleState.paused) {
      final minutes = ref.read(autoLockMinutesProvider).value ?? 5;
      if (minutes <= 0) {
        ref.read(sessionProvider.notifier).lock();
        _pausedAt = null;
        return;
      }
      _pausedAt = DateTime.now();
    } else if (state == AppLifecycleState.resumed) {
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
      home: const LockGate(),
    );
  }
}
