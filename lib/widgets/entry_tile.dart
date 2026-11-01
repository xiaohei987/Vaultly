import 'package:flutter/material.dart';

import '../models/vault_models.dart';

/// 列表条目卡片：头像（首字母 + 预设色）、名称、账号、标记。
class EntryTile extends StatelessWidget {
  const EntryTile({
    super.key,
    required this.entry,
    required this.categoryName,
    this.isWeak = false,
    this.isReused = false,
    this.trailing,
    this.onTap,
  });

  final AccountEntry entry;
  final String categoryName;
  final bool isWeak;
  final bool isReused;
  final Widget? trailing;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListTile(
      onTap: onTap,
      leading: _Avatar(entry: entry),
      title: Text(
        entry.name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(
        [
          if (entry.account.isNotEmpty) entry.account,
          categoryName,
        ].join(' · '),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (isWeak)
            Tooltip(
              message: '弱密码',
              child: Icon(Icons.warning_amber_rounded,
                  color: theme.colorScheme.error, size: 20),
            ),
          if (isReused)
            Tooltip(
              message: '密码重复使用',
              child: Icon(Icons.copy_all_rounded,
                  color: theme.colorScheme.tertiary, size: 20),
            ),
          if (entry.hasTotp)
            Tooltip(
              message: 'TOTP 动态验证码',
              child: Icon(Icons.timer_outlined,
                  color: theme.colorScheme.primary, size: 20),
            ),
          if (entry.favorite)
            const Tooltip(message: '已收藏', child: Icon(Icons.star, size: 20)),
          ?trailing,
        ],
      ),
    );
  }
}

class _Avatar extends StatelessWidget {
  const _Avatar({required this.entry});

  final AccountEntry entry;

  @override
  Widget build(BuildContext context) {
    final colorValue = entry.color.replaceFirst('#', '');
    var color = Theme.of(context).colorScheme.primaryContainer;
    if (colorValue.length == 6 || colorValue.length == 8) {
      final parsed = int.tryParse(
        colorValue.length == 8 ? colorValue.substring(2) : colorValue,
        radix: 16,
      );
      if (parsed != null) {
        color = Color(parsed).withAlpha(255);
      }
    }
    final letter = entry.name.isEmpty ? '?' : entry.name[0].toUpperCase();
    // 预设业务色深浅模式共用：按背景亮度自适应前景色，保证可读性。
    final foreground =
        color.computeLuminance() > 0.5 ? Colors.black87 : Colors.white;
    return Container(
      width: 44,
      height: 44,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Text(
        letter,
        style: TextStyle(
          color: foreground,
          fontWeight: FontWeight.w600,
          fontSize: 17,
        ),
      ),
    );
  }
}
