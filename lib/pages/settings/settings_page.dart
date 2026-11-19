import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../state/providers.dart';
import '../../widgets/section_header.dart';
import '../backup/backup_export_page.dart';
import '../backup/backup_restore_page.dart';
import '../import/csv_import_page.dart';
import '../keepass/kdbx_export_page.dart';
import '../keepass/kdbx_import_page.dart';
import '../keepass/lan_sync_page.dart';
import 'categories_page.dart';
import 'login_security_page.dart';
import 'tags_page.dart';

/// 设置：外观、安全、备份与恢复、数据管理、关于（分组卡片布局）。
///
/// 各分组卡片拆分为独立公共组件（features/0009 桌面设置双栏复用同一
/// 内容，交互逻辑不动、仅承载容器变化）；本页按移动端原样组装。
class SettingsPage extends ConsumerStatefulWidget {
  const SettingsPage({super.key});

  @override
  ConsumerState<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends ConsumerState<SettingsPage> {
  @override
  Widget build(BuildContext context) {
    final session = ref.watch(vaultSessionProvider).value;
    final settings = ref.watch(settingsProvider).value;
    if (session == null || settings == null) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    final needsBackup = settings.needsBackupReminder();
    return Scaffold(
      appBar: AppBar(title: const Text('设置')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          if (needsBackup)
            BackupReminderCard(onRefresh: () => setState(() {})),
          const AppearanceSection(),
          const SecuritySection(),
          const SizedBox(height: 16),
          BackupSection(onRefresh: () => setState(() {})),
          const SizedBox(height: 16),
          const KeePassSection(),
          const SizedBox(height: 16),
          const DataSection(),
          const SizedBox(height: 16),
          const AboutSection(),
        ],
      ),
    );
  }
}

/// 外观分组卡（主题模式分段切换；布局回归见 settings_theme_segment_test）。
class AppearanceSection extends ConsumerWidget {
  const AppearanceSection({super.key, this.embedHeader = true});

  /// 桌面双栏内容面板内不重复展示分区标题（features/0009）。
  final bool embedHeader;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final themeMode = ref.watch(themeModeProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (embedHeader) const SectionHeader('外观'),
        Card(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      Icons.dark_mode_outlined,
                      size: 20,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 12),
                    const Text('主题模式'),
                  ],
                ),
                const SizedBox(height: 12),
                // 默认等宽布局下「跟随系统」段的图标+强制内边距+文字超出均分宽度会折行，
                // 套 FittedBox 让分段先按内容自适应、再整体等比缩放回可用宽度，永不折行。
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: SegmentedButton<ThemeMode>(
                    segments: const [
                      ButtonSegment(
                        value: ThemeMode.system,
                        icon: Icon(Icons.brightness_auto_outlined, size: 18),
                        label: Text('跟随系统'),
                      ),
                      ButtonSegment(
                        value: ThemeMode.light,
                        icon: Icon(Icons.light_mode_outlined, size: 18),
                        label: Text('浅色'),
                      ),
                      ButtonSegment(
                        value: ThemeMode.dark,
                        icon: Icon(Icons.dark_mode_outlined, size: 18),
                        label: Text('深色'),
                      ),
                    ],
                    selected: {themeMode},
                    onSelectionChanged: (selection) => ref
                        .read(themeModeProvider.notifier)
                        .setMode(selection.first),
                  ),
                ),
                const SizedBox(height: 8),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// 安全分组卡（修改主密码 / 登录安全 / 生物识别 / 自动锁定 / 剪贴板 /
/// 立即锁定）。
class SecuritySection extends ConsumerStatefulWidget {
  const SecuritySection({
    super.key,
    this.embedHeader = true,
    this.showLoginSecurityEntry = true,
  });

  /// 桌面双栏内容面板内不重复展示分区标题（features/0009）。
  final bool embedHeader;

  /// 桌面双栏中「登录安全」由左侧目录直达，卡内入口不再重复展示。
  final bool showLoginSecurityEntry;

  @override
  ConsumerState<SecuritySection> createState() => _SecuritySectionState();
}

class _SecuritySectionState extends ConsumerState<SecuritySection> {
  @override
  Widget build(BuildContext context) {
    final session = ref.watch(vaultSessionProvider).value;
    final settings = ref.watch(settingsProvider).value;
    if (session == null || settings == null) {
      return const SizedBox.shrink();
    }
    final biometricEnabled = session.meta?.biometricEnabled ?? false;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (widget.embedHeader) const SectionHeader('安全'),
        Card(
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: [
              ListTile(
                leading: const Icon(Icons.password_outlined),
                title: const Text('修改主密码'),
                subtitle: const Text('新盐重派生 KEK1 并重包装 DEK，不动库数据'),
                onTap: () => _changeMasterPassword(context),
              ),
              if (loginSecurityEntryVisible && widget.showLoginSecurityEntry) ...[
                const Divider(indent: 16, endIndent: 16),
                ListTile(
                  leading: const Icon(Icons.verified_user_outlined),
                  title: const Text('登录安全'),
                  subtitle: Text(
                    (session.meta?.loginTotpEnabled ?? false) ||
                            (session.meta?.trustedDeviceEnabled ?? false)
                        ? '已配置二次验证或可信设备'
                        : '二次验证 / 可信设备扫码解锁（ADR 0014）',
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => _open(context, const LoginSecurityPage()),
                ),
              ],
              const Divider(indent: 16, endIndent: 16),
              SwitchListTile(
                secondary: const Icon(Icons.fingerprint),
                title: const Text('生物识别解锁'),
                subtitle: Text(
                  biometricEnabled
                      ? '已开启（iOS Face ID / Touch ID，Android 指纹 / 人脸）'
                      : '关闭',
                ),
                value: biometricEnabled,
                onChanged: _toggleBiometrics,
              ),
              const Divider(indent: 16, endIndent: 16),
              ListTile(
                leading: const Icon(Icons.lock_clock_outlined),
                title: const Text('自动锁定'),
                subtitle: Text(_autoLockLabel(settings.autoLockMinutes)),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => _pickAutoLock(context),
              ),
              const Divider(indent: 16, endIndent: 16),
              ListTile(
                leading: const Icon(Icons.content_paste_off_outlined),
                title: const Text('剪贴板自动清空'),
                subtitle: Text('${settings.clipboardClearSeconds} 秒后清空'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => _pickClipboardSeconds(context),
              ),
              const Divider(indent: 16, endIndent: 16),
              ListTile(
                leading: const Icon(Icons.lock_outline),
                title: const Text('立即锁定'),
                onTap: () => ref.read(sessionProvider.notifier).lock(),
              ),
            ],
          ),
        ),
      ],
    );
  }

  String _autoLockLabel(int minutes) {
    if (minutes <= 0) {
      return '切后台立即锁定';
    }
    return '退到后台 $minutes 分钟后锁定';
  }

  Future<void> _open(BuildContext context, Widget page) async {
    await Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => page));
    if (mounted) {
      setState(() {});
    }
  }

  Future<void> _toggleBiometrics(bool enable) async {
    final session = ref.read(vaultSessionProvider).value;
    if (session == null) {
      return;
    }
    try {
      if (enable) {
        await session.enableBiometrics();
      } else {
        await session.disableBiometrics();
      }
    } on Object catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('操作失败：$e')));
      }
      return;
    }
    setState(() {});
  }

  Future<void> _changeMasterPassword(BuildContext context) async {
    final session = ref.read(vaultSessionProvider).value;
    if (session == null) {
      return;
    }
    final controller = TextEditingController();
    final confirmController = TextEditingController();
    final currentController = TextEditingController();
    final needCurrent = session.meta?.loginTotpEnabled ?? false;
    final result = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('修改主密码'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (needCurrent) ...[
              TextField(
                controller: currentController,
                obscureText: true,
                enableSuggestions: false,
                autocorrect: false,
                decoration: const InputDecoration(
                    labelText: '当前主密码（解出二次验证密钥以重加密）'),
              ),
              const SizedBox(height: 12),
            ],
            TextField(
              controller: controller,
              obscureText: true,
              decoration: const InputDecoration(labelText: '新主密码（至少 8 位）'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: confirmController,
              obscureText: true,
              decoration: const InputDecoration(labelText: '再次输入新主密码'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('确认修改'),
          ),
        ],
      ),
    );
    if (result != true) {
      return;
    }
    final password = controller.text;
    final error = validatePasswordInput(password, confirmController.text);
    if (error != null) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(error)));
      }
      return;
    }
    try {
      await session.changeMasterPassword(
        password,
        currentPassword: needCurrent ? currentController.text : null,
      );
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('主密码已更新')));
      }
    } on Object catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('修改失败：$e')));
      }
    }
  }

  Future<void> _pickAutoLock(BuildContext context) async {
    final settings = ref.read(settingsProvider).value;
    if (settings == null) {
      return;
    }
    final value = await showDialog<int>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('自动锁定'),
        children: [
          for (final minutes in const [1, 5, 10, 0])
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, minutes),
              child: Text(minutes <= 0 ? '切后台立即锁定' : '$minutes 分钟'),
            ),
        ],
      ),
    );
    if (value == null) {
      return;
    }
    settings.autoLockMinutes = value;
    await settings.save();
    ref.invalidate(autoLockMinutesProvider);
    if (mounted) {
      setState(() {});
    }
  }

  Future<void> _pickClipboardSeconds(BuildContext context) async {
    final settings = ref.read(settingsProvider).value;
    if (settings == null) {
      return;
    }
    final value = await showDialog<int>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('剪贴板自动清空'),
        children: [
          for (final seconds in const [30, 60, 120])
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, seconds),
              child: Text('$seconds 秒'),
            ),
        ],
      ),
    );
    if (value == null) {
      return;
    }
    settings.clipboardClearSeconds = value;
    await settings.save();
    ref.read(clipboardServiceProvider).defaultSeconds = value;
    ref.invalidate(clipboardSecondsProvider);
    if (mounted) {
      setState(() {});
    }
  }
}

/// 备份提醒卡（距上次备份超 30 天或从未备份时展示；桌面置于备份分区）。
class BackupReminderCard extends ConsumerWidget {
  const BackupReminderCard({super.key, this.onRefresh});

  /// 子页返回后刷新提醒展示（lastBackupAt 由导出流程写入）。
  final VoidCallback? onRefresh;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider).value;
    if (settings == null || !settings.needsBackupReminder()) {
      return const SizedBox.shrink();
    }
    final theme = Theme.of(context);
    return Card(
      color: theme.colorScheme.surfaceContainerHighest,
      margin: const EdgeInsets.only(bottom: 8),
      child: ListTile(
        leading: Icon(
          Icons.backup_outlined,
          color: theme.colorScheme.onSurfaceVariant,
        ),
        title: Text(
          '建议定期导出加密备份',
          style: TextStyle(color: theme.colorScheme.onSurface),
        ),
        subtitle: Text(
          settings.lastBackupAt == null
              ? '尚未导出过备份（可选）。遗忘主密码且无备份时数据不可恢复。'
              : '距上次备份已超过 30 天。',
          style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
        ),
        trailing: Icon(
          Icons.chevron_right,
          color: theme.colorScheme.onSurfaceVariant,
        ),
        onTap: () async {
          await Navigator.of(context).push(
            MaterialPageRoute<void>(builder: (_) => const BackupExportPage()),
          );
          onRefresh?.call();
        },
      ),
    );
  }
}

/// 备份与恢复分组卡（features/0002 导出 / 恢复入口）。
class BackupSection extends ConsumerWidget {
  const BackupSection({
    super.key,
    this.onRefresh,
    this.embedHeader = true,
    this.openPage,
  });

  /// 子页返回后刷新宿主（提醒卡 / 图标态）。
  final VoidCallback? onRefresh;

  /// 桌面双栏内容面板内不重复展示分区标题。
  final bool embedHeader;

  /// 子页打开方式（桌面双栏为居中对话框承载，缺省整页路由）。
  final void Function(BuildContext context, Widget page)? openPage;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (embedHeader) const SectionHeader('备份与恢复'),
        Card(
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: [
              ListTile(
                leading: const Icon(Icons.ios_share_outlined),
                title: const Text('导出备份'),
                subtitle: const Text('全库加密导出为 .vaultly 文件'),
                onTap: () => _open(context, const BackupExportPage()),
              ),
              const Divider(indent: 16, endIndent: 16),
              ListTile(
                leading: const Icon(Icons.restore_outlined),
                title: const Text('从备份恢复'),
                subtitle: const Text('选择 .vaultly 文件，覆盖当前库（二次确认）'),
                onTap: () => _open(context, const BackupRestorePage()),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Future<void> _open(BuildContext context, Widget page) async {
    if (openPage != null) {
      openPage!(context, page);
      return;
    }
    await Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => page));
    onRefresh?.call();
  }
}

/// 「KeePass 互操作」分组（features/0007）：导出 / 导入 KDBX 与局域网同步。
/// [onOpenLanSync] 提供时（桌面双栏）局域网同步走内容区切换而非整页路由。
class KeePassSection extends ConsumerWidget {
  const KeePassSection({
    super.key,
    this.onOpenLanSync,
    this.embedHeader = true,
    this.openPage,
  });

  final VoidCallback? onOpenLanSync;

  final bool embedHeader;

  /// 子页打开方式（桌面双栏为居中对话框承载，缺省整页路由）。
  final void Function(BuildContext context, Widget page)? openPage;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final syncState = ref.watch(lanSyncControllerProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (embedHeader) const SectionHeader('KeePass 互操作'),
        Card(
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: [
              ListTile(
                leading: const Icon(Icons.file_download_outlined),
                title: const Text('导出 KDBX'),
                subtitle: const Text('导出为标准 .kdbx（KeePass 生态通用格式）'),
                onTap: () => _open(context, const KdbxExportPage()),
              ),
              const Divider(indent: 16, endIndent: 16),
              ListTile(
                leading: const Icon(Icons.file_upload_outlined),
                title: const Text('导入 KDBX'),
                subtitle: const Text('从 .kdbx 文件合并导入（按修改时间取新）'),
                onTap: () => _open(context, const KdbxImportPage()),
              ),
              const Divider(indent: 16, endIndent: 16),
              ListTile(
                leading: Icon(
                  Icons.lan_outlined,
                  color: syncState.running
                      ? Theme.of(context).colorScheme.primary
                      : null,
                ),
                title: const Text('局域网同步'),
                subtitle: Text(
                  syncState.running
                      ? '运行中 · ${syncState.address ?? ''}'
                      : '托管 .kdbx 供同网 KeePass 应用编辑（默认关闭）',
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => onOpenLanSync != null
                    ? onOpenLanSync!()
                    : _open(context, const LanSyncPage()),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Future<void> _open(BuildContext context, Widget page) async {
    if (openPage != null) {
      openPage!(context, page);
      return;
    }
    await Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => page));
  }
}

/// 数据分组卡（分类 / 标签管理 / CSV 导入）。
class DataSection extends ConsumerWidget {
  const DataSection({super.key, this.embedHeader = true, this.openPage});

  final bool embedHeader;

  /// 子页打开方式（桌面双栏为居中对话框承载，缺省整页路由）。
  final void Function(BuildContext context, Widget page)? openPage;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (embedHeader) const SectionHeader('数据'),
        Card(
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: [
              ListTile(
                leading: const Icon(Icons.category_outlined),
                title: const Text('分类管理'),
                subtitle: const Text('预置：Apple、Google、ChatGPT、导入（不可删除）'),
                onTap: () => _open(context, const CategoriesPage()),
              ),
              const Divider(indent: 16, endIndent: 16),
              ListTile(
                leading: const Icon(Icons.label_outline),
                title: const Text('标签管理'),
                onTap: () => _open(context, const TagsPage()),
              ),
              const Divider(indent: 16, endIndent: 16),
              ListTile(
                leading: const Icon(Icons.upload_file_outlined),
                title: const Text('CSV 导入'),
                subtitle: const Text('从浏览器或其他密码管理器迁移'),
                onTap: () => _open(context, const CsvImportPage()),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Future<void> _open(BuildContext context, Widget page) async {
    if (openPage != null) {
      openPage!(context, page);
      return;
    }
    await Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => page));
  }
}

/// 关于分组卡（加密方案 / 主密码策略 / 版本）。
class AboutSection extends StatelessWidget {
  const AboutSection({super.key});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SectionHeader('关于'),
        Card(
          clipBehavior: Clip.antiAlias,
          child: const Column(
            children: [
              ListTile(
                leading: Icon(Icons.shield_outlined),
                title: Text('加密方案'),
                subtitle: Text('Argon2id + AES-256-GCM，DEK 双包装，密钥不明文落盘'),
              ),
              Divider(indent: 16, endIndent: 16),
              ListTile(
                leading: Icon(Icons.help_outline),
                title: Text('主密码找回'),
                subtitle: Text('无找回。加密备份文件是唯一恢复路径'),
              ),
              Divider(indent: 16, endIndent: 16),
              ListTile(
                leading: Icon(Icons.info_outline),
                title: Text('版本'),
                subtitle: Text('0.1.0'),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// 主密码输入校验（UI 约束，ADR 0006）。
String? validatePasswordInput(String password, String confirm) {
  if (password.length < 8) {
    return '主密码至少 8 位';
  }
  if (password != confirm) {
    return '两次输入不一致';
  }
  return null;
}
