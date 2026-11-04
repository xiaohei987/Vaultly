import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../state/providers.dart';
import '../../widgets/copy_helpers.dart';
import '../../widgets/error_banner.dart';

/// 局域网同步（features/0007）：opt-in 开关，运行中展示服务地址 / 用户名 /
/// 令牌（二维码 + 可复制文本）、修改库密码入口与使用指引。
///
/// 生命周期（changes/0026 / 0027 / 0028）：开启需输入 KeePass 库密码；开启
/// 后随应用进程持续运行，锁库不停服（锁定期间托管副本仍可读、写入被
/// 拒绝，解锁自动恢复）；库密码与 WebDAV 会话令牌随加密库持久化，重启
/// 解锁后自动恢复且地址 / 凭据不变，KeePass 端配置一次终身有效。手动
/// 关闭保留令牌（重新开启沿用）；「修改库密码」停止服务并轮换全部凭据。
class LanSyncPage extends ConsumerWidget {
  const LanSyncPage({super.key});

  Future<void> _toggle(WidgetRef ref, BuildContext context, bool enable) async {
    final controller = ref.read(lanSyncControllerProvider.notifier);
    if (!enable) {
      await controller.stop();
      return;
    }
    final messenger = ScaffoldMessenger.of(context);
    // 开启前确认 KeePass 库密码：与导出一致才能解析托管文件的更新。
    final password = await _promptLibraryPassword(context);
    if (password == null || password.isEmpty) {
      return;
    }
    final error = await controller.start(password);
    if (error != null) {
      messenger.showSnackBar(SnackBar(content: Text(error)));
    }
  }

  /// 修改库密码（changes/0027 / 0028）：弹窗输入新库密码并二次确认；确认
  /// 后同步立即停止并轮换全部凭据（会话令牌仅在改密时轮换），重新开启时
  /// 输入新库密码生效——KeePass 应用侧需以新密码重新配置连接。
  Future<void> _changePassword(WidgetRef ref, BuildContext context) async {
    // 跨 async 使用前先取 messenger（与 _toggle 同款惯例）。
    final messenger = ScaffoldMessenger.of(context);
    final newPassword = await _promptNewLibraryPassword(context);
    if (newPassword == null || newPassword.isEmpty) {
      return;
    }
    await ref
        .read(lanSyncControllerProvider.notifier)
        .stop(rotateTokens: true);
    messenger.showSnackBar(
      const SnackBar(
        content: Text('库密码已更改：同步已停止，请重新开启并输入新库密码'
            '（KeePass 端需重新配置连接）'),
      ),
    );
  }

  /// 新库密码输入弹窗：两行输入（新密码 + 确认），共用显隐切换；校验
  /// 非空与两次一致，错误就地显示在确认行。
  Future<String?> _promptNewLibraryPassword(BuildContext context) {
    final controller = TextEditingController();
    final confirmController = TextEditingController();
    var obscure = true;
    String? error;
    return showDialog<String>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('修改库密码'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                '更改 KeePass 托管库文件的解密密码。确认后局域网同步会'
                '立即停止；重新开启时输入新库密码即可生效。',
              ),
              const SizedBox(height: 12),
              TextField(
                controller: controller,
                autofocus: true,
                obscureText: obscure,
                decoration: InputDecoration(
                  labelText: '新库密码',
                  suffixIcon: IconButton(
                    icon: Icon(
                      obscure
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined,
                    ),
                    tooltip: obscure ? '显示明文' : '隐藏',
                    onPressed: () => setDialogState(() => obscure = !obscure),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: confirmController,
                obscureText: obscure,
                decoration: InputDecoration(
                  labelText: '确认新库密码',
                  errorText: error,
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () {
                final value = controller.text;
                if (value.isEmpty) {
                  setDialogState(() => error = '请输入新库密码');
                  return;
                }
                if (value != confirmController.text) {
                  setDialogState(() => error = '两次输入不一致');
                  return;
                }
                Navigator.pop(dialogContext, value);
              },
              child: const Text('确认修改'),
            ),
          ],
        ),
      ),
    );
  }

  Future<String?> _promptLibraryPassword(BuildContext context) {
    final controller = TextEditingController();
    var obscure = true;
    return showDialog<String>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('输入 KeePass 库密码'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                '这是托管库文件的解密密码：扫码下载后，在 KeePass 应用'
                '打开文件时需输入（开启后可在本页查看）。'
                '与「导出 KDBX」时设定的库密码一致；'
                '仅在本服务运行期间保留于内存，关闭即丢弃。',
              ),
              const SizedBox(height: 12),
              TextField(
                controller: controller,
                autofocus: true,
                obscureText: obscure,
                decoration: InputDecoration(
                  labelText: 'KeePass 库密码',
                  suffixIcon: IconButton(
                    icon: Icon(
                      obscure
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined,
                    ),
                    tooltip: obscure ? '显示明文' : '隐藏',
                    onPressed: () => setDialogState(() => obscure = !obscure),
                  ),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, controller.text),
              child: const Text('开启'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final state = ref.watch(lanSyncControllerProvider);
    final busy = state.busy;
    return Scaffold(
      appBar: AppBar(title: const Text('局域网同步')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          // ---- 开关 ----
          Card(
            clipBehavior: Clip.antiAlias,
            child: SwitchListTile(
              secondary: const Icon(Icons.lan_outlined),
              title: const Text('开启局域网同步'),
              subtitle: Text(
                state.running ? '服务运行中' : '默认关闭。开启后同一 Wi-Fi 内的 '
                    'KeePass 应用可经 WebDAV 打开并编辑库',
              ),
              value: state.running,
              onChanged: busy ? null : (value) => _toggle(ref, context, value),
            ),
          ),
          const SizedBox(height: 12),

          // ---- 运行状态卡 ----
          if (state.running && state.hasCredentials) ...[
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 10,
                        height: 10,
                        decoration: const BoxDecoration(
                          color: Colors.green,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '运行中（仅同一 Wi-Fi 可达）',
                        style: theme.textTheme.titleMedium,
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  _CopyRow(
                    label: '服务地址',
                    value: state.address ?? '',
                    icon: Icons.link_outlined,
                  ),
                  const SizedBox(height: 8),
                  _CopyRow(
                    label: '用户名',
                    value: state.username ?? '',
                    icon: Icons.person_outline,
                  ),
                  const SizedBox(height: 8),
                  _CopyRow(
                    label: '令牌',
                    value: state.token ?? '',
                    icon: Icons.key_outlined,
                  ),
                  const SizedBox(height: 16),
                  // 扫码配置引导页（changes/0024）：编码免凭据的引导页链接，
                  // 扫码一次覆盖「下载库文件导入」与「WebDAV 持续同步配置」
                  // 两条路径；页面内含 Basic Auth 写凭据与步骤指引。
                  Center(
                    child: Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: QrImageView(
                        data: state.setupUrl ?? '',
                        size: 180,
                        backgroundColor: Colors.white,
                      ),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Center(
                    child: Text(
                      '扫码打开配置引导页（下载 / 持续同步指引）',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Icon(
                        Icons.warning_amber_rounded,
                        size: 20,
                        color: theme.colorScheme.error,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '二维码链接即库凭据入口，请勿截图外传；停止服务'
                          '期间不可访问，修改库密码后彻底失效',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: theme.colorScheme.error,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  // 修改库密码（changes/0027）：开启状态下可轮换库密码；
                  // 确认后停服并清除凭据，重新开启时输入新密码生效。
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      onPressed: () => _changePassword(ref, context),
                      icon: const Icon(Icons.password_outlined),
                      label: const Text('修改库密码'),
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (state.error != null) ...[
            const SizedBox(height: 12),
            ErrorBanner(message: state.error!),
          ],
          const SizedBox(height: 12),

          // ---- 使用指引（折叠） ----
          Card(
            clipBehavior: Clip.antiAlias,
            child: Theme(
              data: theme.copyWith(dividerColor: Colors.transparent),
              child: const ExpansionTile(
                leading: Icon(Icons.help_outline),
                title: Text('使用指引（KeePassium / Strongbox）'),
                childrenPadding: EdgeInsets.fromLTRB(16, 0, 16, 16),
                children: [
                  _GuideText(
                    '1. 保持本页服务开启，两台设备连接同一 Wi-Fi；',
                  ),
                  _GuideText(
                    '2. 先在本应用「导出 KDBX」生成库文件，并将库密码设定为'
                    '与本次开启同步时输入的一致；',
                  ),
                  _GuideText(
                    '3. 方式一（一次性导入）：用系统相机扫描上方二维码打开'
                    '配置引导页，点「下载库文件」直接落盘，在「文件」App 中'
                    '以 KeePassium「打开数据库」选取，打开时输入开启服务时'
                    '设定的库密码；',
                  ),
                  _GuideText(
                    '4. 方式二（持续同步，推荐）：引导页已展示 WebDAV 地址、'
                    '用户名与令牌（每行可一键复制），照引导页步骤在 KeePassium'
                    '「添加远程位置」中填入即可；也可在本页复制下方文本行，'
                    '于 KeePassium「打开数据库 → 添加 WebDAV 位置」手动填写'
                    '（扫码之外的兜底途径）；',
                  ),
                  _GuideText(
                    '5. 首次连接 iOS 会弹出「本地网络」权限请求，请选择允许；'
                    '通道为局域网 http 明文传输，传输内容仅是 KDBX 密文，'
                    '无库密码不可解密；',
                  ),
                  _GuideText(
                    '6. 在 KeePassium 中编辑并保存后，Vaultly 会自动合并变更'
                    '并刷新托管文件；Vaultly 侧变更也会自动刷新托管副本，'
                    'KeePassium 中刷新即可取到最新。开启后服务持续运行：'
                    '锁库期间托管文件仍可读但不可写（KeePass 侧保存会被'
                    '拒绝，解锁后重试即可），解锁后自动恢复同步；退出应用'
                    '后再次进入并解锁，服务地址、用户名与令牌保持不变，'
                    'KeePassium 已配置的远程位置无需重新添加。手动关闭'
                    '开关后重新开启沿用原凭据；「修改库密码」会轮换全部'
                    '凭据，届时 KeePass 端需重新配置连接。',
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 可复制信息行（地址 / 用户名 / 令牌共用）。
class _CopyRow extends StatelessWidget {
  const _CopyRow({
    required this.label,
    required this.value,
    required this.icon,
  });

  final String label;
  final String value;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      children: [
        Icon(icon, size: 18, color: theme.colorScheme.onSurfaceVariant),
        const SizedBox(width: 8),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              Text(value, style: theme.textTheme.bodyMedium),
            ],
          ),
        ),
        IconButton(
          icon: const Icon(Icons.copy_outlined, size: 18),
          tooltip: '复制$label',
          onPressed: () =>
              copyWithAutoClear(context, value, label: label),
        ),
      ],
    );
  }
}

/// 指引条目（无状态纯文本）。
class _GuideText extends StatelessWidget {
  const _GuideText(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Text(
        text,
        style: Theme.of(context).textTheme.bodySmall?.copyWith(height: 1.5),
      ),
    );
  }
}
