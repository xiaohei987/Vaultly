import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'state/providers.dart';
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
    if (state == AppLifecycleState.paused) {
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
    return MaterialApp(
      title: 'Vaultly',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF045AB0)),
        useMaterial3: true,
        inputDecorationTheme: const InputDecorationTheme(
          border: OutlineInputBorder(),
        ),
      ),
      darkTheme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF045AB0),
          brightness: Brightness.dark,
        ),
        useMaterial3: true,
        inputDecorationTheme: const InputDecorationTheme(
          border: OutlineInputBorder(),
        ),
      ),
      home: const LockGate(),
    );
  }
}
