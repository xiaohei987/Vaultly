import 'package:flutter/material.dart';

import '../services/weak_password.dart';

/// 密码强度条（弱密码检测的实时呈现，不入库）。
///
/// 三档梯度：弱（error 红）→ 良好（tertiary 安全绿）→ 优秀（primary 蓝）。
/// 「优秀」为组件侧呈现规则：非弱且长度 ≥ 12 位。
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
    final strong = password.length >= 12;
    final color = result.isWeak
        ? theme.colorScheme.error
        : strong
            ? theme.colorScheme.primary
            : theme.colorScheme.tertiary;
    final value = result.isWeak ? 0.3 : (strong ? 1.0 : 0.7);
    final label = result.isWeak
        ? '弱密码：${result.reasons.first}'
        : strong
            ? '强度优秀'
            : '强度良好';
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        children: [
          Expanded(
            child: LinearProgressIndicator(
              value: value,
              minHeight: 6,
              borderRadius: BorderRadius.circular(999),
              color: color,
            ),
          ),
          const SizedBox(width: 8),
          Text(
            label,
            style: theme.textTheme.labelSmall?.copyWith(color: color),
          ),
        ],
      ),
    );
  }
}
