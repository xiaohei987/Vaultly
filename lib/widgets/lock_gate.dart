import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../pages/home_shell.dart';
import '../pages/onboarding_page.dart';
import '../pages/unlock_page.dart';
import '../state/providers.dart';

/// 启动门：按会话阶段路由到引导 / 解锁 / 主界面。
class LockGate extends ConsumerWidget {
  const LockGate({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final session = ref.watch(sessionProvider);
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
    return Scaffold(
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.lock_outline, size: 64),
            const SizedBox(height: 16),
            Text('Vaultly', style: Theme.of(context).textTheme.headlineSmall),
            const SizedBox(height: 24),
            if (error == null)
              const CircularProgressIndicator()
            else ...[
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: Text(
                  error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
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
