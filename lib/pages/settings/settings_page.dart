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
import 'tags_page.dart';

/// 设置：外观、安全、备份与恢复、数据管理、关于（分组卡片布局）。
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
    final theme = Theme.of(context);
    final needsBackup = settings.needsBackupReminder();
    final themeMode = ref.watch(themeModeProvider);
    final biometricEnabled = session.meta?.biometricEnabled ?? false;
    return Scaffold(
      appBar: AppBar(title: const Text('设置')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          if (needsBackup)
            Card(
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
                onTap: () => _open(context, const BackupExportPage()),
              ),
            ),
          const SectionHeader('外观'),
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
          const SizedBox(height: 16),
          const SectionHeader('安全'),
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
          const SizedBox(height: 16),
          const SectionHeader('备份与恢复'),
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
          const SizedBox(height: 16),
          const _KeepPassGroup(),
          const SizedBox(height: 16),
          const SectionHeader('数据'),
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
          const SizedBox(height: 16),
          const SectionHeader('关于'),
          Card(
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                const ListTile(
                  leading: Icon(Icons.shield_outlined),
                  title: Text('加密方案'),
                  subtitle: Text('Argon2id + AES-256-GCM，DEK 双包装，密钥不明文落盘'),
                ),
                const Divider(indent: 16, endIndent: 16),
                const ListTile(
                  leading: Icon(Icons.help_outline),
                  title: Text('主密码找回'),
                  subtitle: Text('无找回。加密备份文件是唯一恢复路径'),
                ),
                const Divider(indent: 16, endIndent: 16),
                const ListTile(
                  leading: Icon(Icons.info_outline),
                  title: Text('版本'),
                  subtitle: Text('0.1.0'),
                ),
              ],
            ),
          ),
        ],
      ),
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
    final controller = TextEditingController();
    final confirmController = TextEditingController();
    final result = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('修改主密码'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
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
      await ref
          .read(vaultSessionProvider)
          .value!
          .changeMasterPassword(password);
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

/// 「KeePass 互操作」分组（features/0007）：导出 / 导入 KDBX 与局域网同步。
class _KeepPassGroup extends ConsumerWidget {
  const _KeepPassGroup();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final syncState = ref.watch(lanSyncControllerProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SectionHeader('KeePass 互操作'),
        Card(
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: [
              ListTile(
                leading: const Icon(Icons.file_download_outlined),
                title: const Text('导出 KDBX'),
                subtitle: const Text('导出为标准 .kdbx（KeePass 生态通用格式）'),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const KdbxExportPage(),
                  ),
                ),
              ),
              const Divider(indent: 16, endIndent: 16),
              ListTile(
                leading: const Icon(Icons.file_upload_outlined),
                title: const Text('导入 KDBX'),
                subtitle: const Text('从 .kdbx 文件合并导入（按修改时间取新）'),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const KdbxImportPage(),
                  ),
                ),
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
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const LanSyncPage(),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
