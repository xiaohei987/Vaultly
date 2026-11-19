import 'package:flutter/material.dart';

import '../../theme/desktop_tokens.dart';

/// 桌面导航单项（features/0009）：图标 + 名称（+ 计数），悬浮 / 激活态
/// 由桌面密度 token 驱动（选中：容器底色 + 左侧强调色指示条）。桌面
/// 侧栏与设置双栏目录共用；[collapsed] 为 64px 图标条形态（悬浮
/// tooltip 显示名称）。
class DesktopNavItem extends StatefulWidget {
  const DesktopNavItem({
    super.key,
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
    this.count,
    this.showCount = true,
    this.collapsed = false,
    this.danger = false,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  /// 计数（null 不展示）。
  final int? count;

  /// 空计数（0）是否展示；回收站等角标类计数为 false。
  final bool showCount;

  final bool collapsed;

  /// 回收站非空计数角标用错误色。
  final bool danger;

  @override
  State<DesktopNavItem> createState() => _DesktopNavItemState();
}

class _DesktopNavItemState extends State<DesktopNavItem> {
  bool _hovering = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final selected = widget.selected;
    Color background = Colors.transparent;
    if (selected) {
      background = DesktopTokens.selectedOverlay(scheme);
    } else if (_hovering) {
      background = DesktopTokens.hoverOverlay(scheme);
    }
    // 侧栏 64↔220 宽度过渡期间，窄于 120px 时按图标条形态渲染，
    // 避免展开形态的最小固有宽度在过渡中溢出。
    final collapsed = widget.collapsed;
    return LayoutBuilder(
      builder: (context, constraints) {
        final tight = !collapsed && constraints.maxWidth < 120;
        return _buildItem(
          context,
          theme,
          scheme,
          background,
          collapsed: collapsed || tight,
        );
      },
    );
  }

  Widget _buildItem(
    BuildContext context,
    ThemeData theme,
    ColorScheme scheme,
    Color background, {
    required bool collapsed,
  }) {
    final selected = widget.selected;
    final foreground = selected ? scheme.onSurface : scheme.onSurfaceVariant;
    final showBadge = widget.danger && (widget.count ?? 0) > 0;

    final content = Row(
      children: [
        if (selected && !collapsed)
          Container(
            width: DesktopTokens.selectedIndicatorWidth,
            height: 20,
            margin: const EdgeInsets.only(left: 2),
            decoration: BoxDecoration(
              color: scheme.primary,
              borderRadius: BorderRadius.circular(2),
            ),
          )
        else
          const SizedBox(width: 5),
        Icon(widget.icon, size: 20, color: foreground),
        if (!collapsed) ...[
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              widget.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: foreground,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
              ),
            ),
          ),
          if (showBadge)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
              decoration: BoxDecoration(
                color: scheme.errorContainer,
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                '${widget.count}',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: scheme.onErrorContainer,
                ),
              ),
            )
          else if (widget.count != null && widget.showCount)
            Text(
              '${widget.count}',
              style: theme.textTheme.labelSmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
        ],
        const SizedBox(width: 12),
      ],
    );

    final item = Tooltip(
      message: collapsed ? widget.label : '',
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(8),
          child: InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: widget.onTap,
            onHover: (v) => setState(() => _hovering = v),
            child: AnimatedContainer(
              duration: DesktopTokens.transition,
              height: collapsed ? 40 : DesktopTokens.rowHeight,
              decoration: BoxDecoration(
                color: background,
                borderRadius: BorderRadius.circular(8),
              ),
              child: collapsed
                  ? Center(child: content)
                  : Align(alignment: Alignment.centerLeft, child: content),
            ),
          ),
        ),
      ),
    );

    return Semantics(
      button: true,
      selected: selected,
      label: widget.label,
      child: collapsed ? Center(child: item) : item,
    );
  }
}
