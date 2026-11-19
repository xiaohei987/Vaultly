import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../models/vault_models.dart';

import '../../core/desktop_env.dart';
import '../../state/providers.dart';
import '../../widgets/copy_helpers.dart';
import '../../widgets/error_banner.dart';

/// 局域网同步页（移动端整页骨架）；表体为 [LanSyncBody]，桌面双栏 /
/// 桌面整页复用（features/0009）。
class LanSyncPage extends StatelessWidget {
  const LanSyncPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('局域网同步')),
      body: const LanSyncBody(),
    );
  }
}

/// 局域网同步内容体（features/0007）：opt-in 开关，运行中展示服务地址 /
/// 用户名 / 令牌（二维码 + 可复制文本）、修改库密码入口与使用指引。
///
/// 生命周期（changes/0026 / 0027 / 0028）：开启需输入 KeePass 库密码；开启
/// 后随应用进程持续运行，锁库不停服（锁定期间托管副本仍可读、写入被
/// 拒绝，解锁自动恢复）；库密码与 WebDAV 会话令牌随加密库持久化，重启
/// 解锁后自动恢复且地址 / 凭据不变，KeePass 端配置一次终身有效。手动
/// 关闭保留令牌（重新开启沿用）；「修改库密码」停止服务并轮换全部凭据。
///
/// [wide] 为桌面并列布局（features/0009）：开关 + 运行状态卡左列、使用
/// 指引右列；移动端保持单列滚动。
class LanSyncBody extends ConsumerWidget {
  const LanSyncBody({super.key, this.wide = false});

  final bool wide;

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
    await ref.read(lanSyncControllerProvider.notifier).stop(rotateTokens: true);
    messenger.showSnackBar(
      const SnackBar(
        content: Text(
          '库密码已更改：同步已停止，请重新开启并输入新库密码'
          '（KeePass 端需重新配置连接）',
        ),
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
                '打开文件时需输入。与「导出 KDBX」时设定的库密码一致；'
                '开启后随账号库加密保存，以便解锁后自动恢复同步。',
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

  // ---- 内容卡片（单列 / 宽屏并列共用） ----

  Widget _switchCard(BuildContext context, WidgetRef ref, LanSyncState state) {
    return Card(
      clipBehavior: Clip.antiAlias,
      child: SwitchListTile(
        secondary: const Icon(Icons.lan_outlined),
        title: const Text('开启局域网同步'),
        subtitle: Text(
          state.running
              ? '服务运行中'
              : '默认关闭。开启后同一 Wi-Fi 内的 '
                    'KeePass 应用可经 WebDAV 打开并编辑库',
        ),
        value: state.running,
        onChanged: state.busy ? null : (value) => _toggle(ref, context, value),
      ),
    );
  }

  Widget _statusCard(BuildContext context, WidgetRef ref, LanSyncState state) {
    final theme = Theme.of(context);
    return Container(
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
              Expanded(
                child: Text('服务已开启（局域网直连）', style: theme.textTheme.titleMedium),
              ),
            ],
          ),
          const SizedBox(height: 12),
          _CopyRow(
            label: '服务地址',
            value: state.address ?? '未找到可用局域网地址，请检查网络并刷新',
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
          // 桌面无相机（features/0008）：不展示扫码入口，手动照
          // 上方地址 / 用户名 / 令牌配置。
          if (!DesktopEnv.isDesktop) ...[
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
          ],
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
                  DesktopEnv.isDesktop
                      ? '以上凭据即库写入入口，请勿外传；停止服务期间'
                            '不可访问，修改库密码后彻底失效'
                      : '二维码链接即库凭据入口，请勿截图外传；停止服务'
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
    );
  }

  Widget _syncProgressCard(
    BuildContext context,
    WidgetRef ref,
    LanSyncState state,
  ) {
    final progress = state.progress;
    String time(DateTime? value) =>
        value == null ? '暂无' : value.toLocal().toString().split('.').first;
    final host = Uri.tryParse(state.address ?? '')?.host;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('数据同步状态', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            Text('最近请求：${time(progress.lastRequest)}'),
            Text('最近合并成功：${time(progress.lastSuccess)}'),
            if (progress.lastSuccess != null)
              Text(
                '上次合并：新增 ${progress.added} · 修改 ${progress.updated} · 删除 ${progress.deleted}',
              ),
            if (progress.lastSuccess == null)
              const Text('尚未收到并合并 KeePassium 的保存；服务开启不代表已同步。'),
            if (progress.error != null)
              Semantics(
                liveRegion: true,
                child: Text(
                  progress.error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            if (progress.addressChanged)
              const Text('局域网地址已变化，请更新 KeePassium 的 WebDAV 地址及代理旁路地址。'),
            if (state.addresses.length > 1) ...[
              const SizedBox(height: 8),
              DropdownButtonFormField<String>(
                key: ValueKey(host),
                initialValue: host,
                decoration: const InputDecoration(labelText: '用于连接的本机地址'),
                items: [
                  for (final address in state.addresses)
                    DropdownMenuItem(value: address, child: Text(address)),
                ],
                onChanged: (value) {
                  if (value != null) {
                    ref
                        .read(lanSyncControllerProvider.notifier)
                        .selectAddress(value);
                  }
                },
              ),
            ],
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: () => ref
                      .read(lanSyncControllerProvider.notifier)
                      .refreshNetwork(),
                  icon: const Icon(Icons.refresh),
                  label: const Text('刷新地址'),
                ),
                OutlinedButton(
                  onPressed: () => ref
                      .read(lanSyncControllerProvider.notifier)
                      .retryExport(),
                  child: const Text('重试生成托管文件'),
                ),
                if (state.pendingUploadIds.isNotEmpty)
                  FilledButton(
                    onPressed: () => _showConflicts(
                      context,
                      ref,
                      state.pendingUploadIds.first,
                    ),
                    child: Text('处理冲突（${state.pendingUploadIds.length} 次上传）'),
                  ),
              ],
            ),
            const Divider(height: 24),
            Text(
              'Shadowrocket 全局代理',
              style: Theme.of(context).textTheme.titleSmall,
            ),
            const SizedBox(height: 8),
            const Text(
              '保持全局代理，在当前配置的「通用 → TUN 旁路路由」中加入下方本机地址。'
              '不同版本入口可能不同；这是直连例外，仅添加 DIRECT 规则在全局代理下可能不生效。',
            ),
            if (host != null && host.isNotEmpty)
              _CopyRow(
                label: 'Vaultly 单地址旁路',
                value: '$host/32',
                icon: Icons.route_outlined,
              ),
            const Text(
              '保存配置并重新连接代理，再在 KeePassium 重试。'
              '若仍失败，先临时断开代理对照测试，并检查 iPhone 的局域网访问权限。',
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _showConflicts(
    BuildContext context,
    WidgetRef ref,
    String id,
  ) async {
    final controller = ref.read(lanSyncControllerProvider.notifier);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final preview = await controller.previewConflict(id);
      if (!context.mounted) return;
      final choices = await showDialog<Map<String, bool>>(
        context: context,
        builder: (_) => _ConflictDialog(preview: preview),
      );
      if (choices == null || !context.mounted) return;
      final error = await controller.resolveConflict(preview, choices);
      if (!context.mounted) return;
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            error ?? '冲突已处理，请在 KeePassium 重新加载远程数据库；原上传中的其余改动已一并合并。',
          ),
        ),
      );
    } on Object catch (_) {
      if (context.mounted) {
        messenger.showSnackBar(
          const SnackBar(content: Text('无法读取冲突，请确认账号库已解锁后重试')),
        );
      }
    }
  }

  Widget _guideCard(BuildContext context) {
    return Card(
      clipBehavior: Clip.antiAlias,
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: const ExpansionTile(
          leading: Icon(Icons.help_outline),
          title: Text('使用指引（KeePassium / Strongbox）'),
          childrenPadding: EdgeInsets.fromLTRB(16, 0, 16, 16),
          children: [
            _GuideText('1. 保持本页服务开启，两台设备连接同一 Wi-Fi；'),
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
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(lanSyncControllerProvider);
    final switchCard = _switchCard(context, ref, state);
    final statusCards = [
      if (state.running && state.hasCredentials)
        _statusCard(context, ref, state),
      if (state.running) ...[
        const SizedBox(height: 12),
        _syncProgressCard(context, ref, state),
      ],
      if (state.error != null) ...[
        const SizedBox(height: 12),
        ErrorBanner(message: state.error!),
      ],
    ];
    if (wide) {
      // 桌面并列布局（features/0009）：左列开关 + 运行状态卡，右列使用指引。
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            flex: 3,
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                switchCard,
                const SizedBox(height: 12),
                ...statusCards,
              ],
            ),
          ),
          Expanded(
            flex: 2,
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [_guideCard(context)],
            ),
          ),
        ],
      );
    }
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        switchCard,
        const SizedBox(height: 12),
        ...statusCards,
        const SizedBox(height: 12),
        _guideCard(context),
      ],
    );
  }
}

/// 逐条选择，取消不丢弃上传；默认不展示密码与 TOTP 机密。
class _ConflictDialog extends StatefulWidget {
  const _ConflictDialog({required this.preview});
  final LanSyncConflictPreview preview;

  @override
  State<_ConflictDialog> createState() => _ConflictDialogState();
}

class _ConflictDialogState extends State<_ConflictDialog> {
  final _choices = <String, bool>{};
  bool _reveal = false;

  Widget _version(
    String label,
    AccountEntry? entry, {
    String? category,
    List<String> tags = const [],
  }) {
    if (entry == null) return Text('$label：删除此账号');
    String secret(String value) => value.isEmpty
        ? '（空）'
        : _reveal
        ? value
        : '••••••••';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '$label${entry.deletedAt != null ? '（回收站）' : ''}',
            style: Theme.of(context).textTheme.titleSmall,
          ),
          Text('名称：${entry.name}'),
          Text('账号：${entry.account}'),
          Text('密码：${secret(entry.password)}'),
          Text('TOTP 密钥：${secret(entry.totpSecret)}'),
          if (entry.hasTotp)
            Text(
              'TOTP：${entry.totpAlgorithm.name} / ${entry.totpDigits} 位 / ${entry.totpPeriod} 秒',
            ),
          Text('分类：${category ?? '其他'}'),
          Text('标签：${tags.join('、')}'),
          Text('收藏：${entry.favorite ? '是' : '否'} · 图标：${entry.icon}'),
          Text('备注：${entry.note}'),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('选择冲突版本'),
    content: SizedBox(
      width: 560,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * .65,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('本次上传尚未合并。请为每个冲突选择保留版本，再合并整次上传。'),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('显示密码和 TOTP 密钥'),
                value: _reveal,
                onChanged: (value) => setState(() => _reveal = value),
              ),
              if (widget.preview.conflicts.isEmpty)
                const Text('当前已无同秒冲突，可以重新核对并合并这次上传。'),
              for (final conflict in widget.preview.conflicts) ...[
                const Divider(),
                _version(
                  'Vaultly 版本',
                  conflict.local,
                  category: conflict.localCategory,
                  tags: conflict.localTags,
                ),
                _version(
                  'KeePassium 版本',
                  conflict.incoming,
                  category: conflict.incomingCategory,
                  tags: conflict.incomingTags,
                ),
                SegmentedButton<bool>(
                  segments: const [
                    ButtonSegment(value: false, label: Text('保留 Vaultly')),
                    ButtonSegment(value: true, label: Text('采用 KeePassium')),
                  ],
                  emptySelectionAllowed: true,
                  selected: _choices.containsKey(conflict.id)
                      ? {_choices[conflict.id]!}
                      : {},
                  onSelectionChanged: (values) => setState(() {
                    if (values.isEmpty) {
                      _choices.remove(conflict.id);
                    } else {
                      _choices[conflict.id] = values.first;
                    }
                  }),
                ),
              ],
            ],
          ),
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('稍后处理'),
      ),
      FilledButton(
        onPressed: _choices.length == widget.preview.conflicts.length
            ? () => Navigator.pop(context, _choices)
            : null,
        child: const Text('确认并合并上传'),
      ),
    ],
  );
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
          onPressed: () => copyWithAutoClear(context, value, label: label),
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
