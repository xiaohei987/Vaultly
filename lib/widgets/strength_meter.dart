import 'package:flutter/material.dart';

import '../services/weak_password.dart';

/// 密码强度条（弱密码检测的实时呈现，不入库）。
class StrengthMeter extends StatelessWidget {
  const StrengthMeter({super.key, required this.password});

  final String password;

  @override
  Widget build(BuildContext context) {
    if (password.isEmpty) {
      return const SizedBox.shrink();
    }
    final result = const WeakPasswordDetector().evaluate(password);
    final theme = Theme.of(context);
    final color = result.isWeak
        ? theme.colorScheme.error
        : theme.colorScheme.primary;
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(
        children: [
          Expanded(
            child: LinearProgressIndicator(
              value: result.isWeak ? 0.3 : 1.0,
              minHeight: 4,
              color: color,
            ),
          ),
          const SizedBox(width: 8),
          Text(
            result.isWeak ? '弱密码：${result.reasons.first}' : '强度良好',
            style: theme.textTheme.labelSmall?.copyWith(color: color),
          ),
        ],
      ),
    );
  }
}
