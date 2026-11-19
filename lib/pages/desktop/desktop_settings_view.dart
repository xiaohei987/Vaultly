import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../state/providers.dart';
import '../../theme/desktop_tokens.dart';
import '../settings/login_security_page.dart';
import '../settings/settings_page.dart';
import 'desktop_nav_tile.dart';
import 'desktop_view.dart';

/// 桌面设置双栏（features/0009）：左侧目录常驻（沿用现有设置分组），
/// 右侧内容面板随目录项切换。现有各设置交互逻辑不动，仅承载容器变化。
///
/// 子功能页桌面化：备份导出 / 恢复、CSV 导入、KDBX 导出 / 导入、分类 /
/// 标签管理以居中对话框承载（文件走系统对话框，通道行为不变）；登录
/// 安全以 wide 卡片分区内容面板承载；局域网同步切换到内容区整页视图。
enum _SettingsSection {
  appearance('外观', Icons.dark_mode_outlined),
  security('安全', Icons.security_outlined),
  loginSecurity('登录安全', Icons.verified_user_outlined),
  backup('备份与恢复', Icons.backup_outlined),
  keepass('KeePass 互操作', Icons.vpn_key_outlined),
  data('数据', Icons.storage_outlined),
  about('关于', Icons.info_outline);

  const _SettingsSection(this.label, this.icon);

  final String label;
  final IconData icon;
}

class DesktopSettingsView extends ConsumerStatefulWidget {
  const DesktopSettingsView({super.key});

  @override
  ConsumerState<DesktopSettingsView> createState() =>
      _DesktopSettingsViewState();
}

class _DesktopSettingsViewState extends ConsumerState<DesktopSettingsView> {
  _SettingsSection _section = _SettingsSection.appearance;

  /// 子页对话框关闭后刷新（备份提醒 / 图标态随 lastBackupAt 变化）。
  void _refresh() => setState(() {});

  /// 子页流程在桌面以居中对话框承载（features/0009 第 7 节）：页面组件
  /// 原样嵌入（自带标题栏），窗口过小时自适应收窄；关闭后刷新宿主。
  Future<void> _openPageDialog(
    BuildContext context,
    Widget page,
  ) async {
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) {
        final size = MediaQuery.of(dialogContext).size;
        return Dialog(
          child: SizedBox(
            width: size.width.clamp(0, 640).toDouble(),
            height: (size.height * 0.85).clamp(0.0, 640.0).toDouble(),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(24),
              child: page,
            ),
          ),
        );
      },
    );
    _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final session = ref.watch(vaultSessionProvider).value;
    if (session == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final theme = Theme.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 左侧目录：常驻可见。
        SizedBox(
          width: DesktopTokens.settingsNavWidth,
          child: ListView(
            padding: const EdgeInsets.all(12),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
                child: Text('设置', style: theme.textTheme.titleLarge),
              ),
              for (final section in _SettingsSection.values)
                DesktopNavItem(
                  icon: section.icon,
                  label: section.label,
                  selected: _section == section,
                  onTap: () => setState(() => _section = section),
                ),
            ],
          ),
        ),
        const VerticalDivider(width: 1),
        // 右侧内容面板：随目录项切换。
        Expanded(
          child: AnimatedSwitcher(
            duration: DesktopTokens.transition,
            child: KeyedSubtree(
              key: ValueKey(_section),
              child: _buildContent(context),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildContent(BuildContext context) {
    void openLanSync() {
      ref.read(desktopViewProvider.notifier).show(DesktopView.lanSync);
    }

    return switch (_section) {
      _SettingsSection.appearance => ListView(
          padding: const EdgeInsets.all(16),
          children: const [AppearanceSection(embedHeader: false)],
        ),
      _SettingsSection.security => ListView(
          padding: const EdgeInsets.all(16),
          children: [
            SecuritySection(
              embedHeader: false,
              showLoginSecurityEntry: false,
            ),
          ],
        ),
      _SettingsSection.loginSecurity => const LoginSecurityBody(wide: true),
      _SettingsSection.backup => ListView(
          padding: const EdgeInsets.all(16),
          children: [
            const BackupReminderCard(),
            const SizedBox(height: 4),
            BackupSection(
              embedHeader: false,
              openPage: _openPageDialog,
            ),
          ],
        ),
      _SettingsSection.keepass => ListView(
          padding: const EdgeInsets.all(16),
          children: [
            KeePassSection(
              embedHeader: false,
              onOpenLanSync: openLanSync,
              openPage: _openPageDialog,
            ),
          ],
        ),
      _SettingsSection.data => ListView(
          padding: const EdgeInsets.all(16),
          children: [
            DataSection(embedHeader: false, openPage: _openPageDialog),
          ],
        ),
      _SettingsSection.about => ListView(
          padding: const EdgeInsets.all(16),
          children: const [AboutSection()],
        ),
    };
  }
}
