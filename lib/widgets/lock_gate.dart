import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../pages/home_shell.dart';
import '../pages/onboarding_page.dart';
import '../pages/unlock_page.dart';
import '../state/providers.dart';
import 'auth_shell.dart';

/// 启动门：按会话阶段路由到引导 / 解锁 / 主界面。
///
/// 阶段离开「已解锁」时清空导航栈（popUntil 首页），
/// 避免锁定后残留含明文凭据的历史页面（features/0001 安全能力）。
class LockGate extends ConsumerWidget {
  const LockGate({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final session = ref.watch(sessionProvider);
    ref.listen<SessionState>(sessionProvider, (previous, next) {
      if (previous?.phase == AppPhase.unlocked &&
          next.phase != AppPhase.unlocked) {
        appNavigatorKey.currentState?.popUntil((route) => route.isFirst);
      }
    });
    switch (session.phase) {
      case AppPhase.loading:
        return const _LoadingScaffold(error: null);
      case AppPhase.noVault:
        return const OnboardingPage();
      case AppPhase.locked:
        return const UnlockPage();
      case AppPhase.unlocked:
        return const HomeShell();
    }
  }
}

class _LoadingScaffold extends StatelessWidget {
  const _LoadingScaffold({this.error});

  final String? error;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const BrandMark(),
            const SizedBox(height: 16),
            Text('Vaultly', style: theme.textTheme.headlineSmall),
            const SizedBox(height: 24),
            if (error == null)
              const CircularProgressIndicator()
            else ...[
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: Text(
                  error!,
                  style: TextStyle(color: theme.colorScheme.error),
                  textAlign: TextAlign.center,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
