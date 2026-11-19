import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../core/desktop_env.dart';
import '../../services/totp.dart';
import '../../state/providers.dart';
import '../../widgets/error_banner.dart';
import '../../widgets/section_header.dart';

/// 登录安全管理页（移动端整页骨架）；表体为 [LoginSecurityBody]，桌面
/// 设置双栏以 wide 卡片分区复用（features/0009）。
class LoginSecurityPage extends StatelessWidget {
  const LoginSecurityPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('登录安全')),
      body: const LoginSecurityBody(),
    );
  }
}

/// 登录安全管理内容体（ADR 0014，桌面端首期）：登录二次验证（TOTP）
/// 绑定 / 解绑，可信设备（手机）配对 / 解绑。
///
/// 绑定流程：生成随机 secret → 展示 otpauth:// 二维码与手动文本 →
/// 用户以任意标准验证器出码 → 输当前码 + 主密码校验通过 → 以 KEK1
/// 包裹落 meta 侧车。明示「验证器丢失则主密码通道不可用」且无找回。
/// 配对流程：发起后展示配对二维码，手机扫码 + 本机认证 + 确认后接收
/// 解锁密钥；桌面只留包装记录。
///
/// [wide] 为桌面卡片分区布局（features/0009）：二次验证与可信设备两卡
/// 并列；移动端保持单列。
class LoginSecurityBody extends ConsumerStatefulWidget {
  const LoginSecurityBody({super.key, this.wide = false});

  final bool wide;

  @override
  ConsumerState<LoginSecurityBody> createState() => _LoginSecurityBodyState();
}

class _LoginSecurityBodyState extends ConsumerState<LoginSecurityBody> {
  /// 配对入口平台限制（changes/0037）：仅桌面端可发起配对——配对码由
  /// 桌面出、手机扫，手机端自己发起没有可扫端（手机可给自己出配对码）。
  bool get canPair => DesktopEnv.isDesktop;

  bool _pairing = false;
  TrustedDeviceInvitation? _pairInvite;
  String? _pairError;

  @override
  void dispose() {
    unawaited(_pairInvite?.listener.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final session = ref.watch(vaultSessionProvider).value;
    final meta = session?.meta;
    if (session == null || meta == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final totpCard = _totpCard(context, meta);
    final deviceCard = _deviceCard(context, meta);
    if (widget.wide) {
      // 桌面卡片分区（features/0009）：两卡并列，等宽填充。
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: ListView(padding: const EdgeInsets.all(16), children: [totpCard])),
          const SizedBox(width: 16),
          Expanded(child: ListView(padding: const EdgeInsets.all(16), children: [deviceCard])),
        ],
      );
    }
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        const SectionHeader('登录二次验证（TOTP）'),
        totpCard,
        const SizedBox(height: 16),
        const SectionHeader('可信设备（手机扫码解锁）'),
        deviceCard,
      ],
    );
  }

  Widget _totpCard(BuildContext context, VaultMeta meta) {
    final theme = Theme.of(context);
    final totpEnabled = meta.loginTotpEnabled;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          ListTile(
            leading: const Icon(Icons.verified_user_outlined),
            title: Text(totpEnabled ? '已绑定' : '未绑定'),
            subtitle: Text(
              totpEnabled
                  ? '主密码解锁需再输入验证器当前验证码；生物识别与扫码解锁不受门禁'
                  : '绑定后主密码解锁需再输验证器验证码（双因子）',
            ),
            trailing: FilledButton.tonal(
              onPressed: totpEnabled
                  ? () => _unbindTotp(context)
                  : () => _bindTotpFlow(context),
              child: Text(totpEnabled ? '解绑' : '绑定'),
            ),
          ),
          const Divider(indent: 16, endIndent: 16),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: Text(
              '验证器丢失则主密码通道不可用，且不提供任何恢复入口；'
              '仍可用生物识别或扫码解锁通道。请保持加密备份可恢复。',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.error,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _deviceCard(BuildContext context, VaultMeta meta) {
    final devicePaired = meta.trustedDeviceEnabled;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          if (_pairing && _pairInvite != null) ...[
            Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                children: [
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: QrImageView(
                      data: _pairInvite!.uri,
                      size: 200,
                      backgroundColor: Colors.white,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '手机 Vaultly「扫码」识别，本机认证并确认后完成配对',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ),
            ),
            if (_pairError != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: ErrorBanner(message: _pairError!),
              ),
            OutlinedButton(
              onPressed: () async {
                await _pairInvite?.listener.cancel();
                if (mounted) {
                  setState(() {
                    _pairing = false;
                    _pairInvite = null;
                  });
                }
              },
              child: const Text('取消配对'),
            ),
          ] else ...[
            ListTile(
              leading: const Icon(Icons.smartphone_outlined),
              title: Text(devicePaired ? '已配对' : '未配对'),
              subtitle: Text(
                devicePaired
                    ? '锁定页可用「手机扫码解锁」直接进入（免主密码免二次验证）'
                    : canPair
                        ? '配对后手机保管解锁密钥，桌面锁定页扫码直接进入'
                        // 平台限制（changes/0037）：手机端不能自己发起配对
                        // （手机可给自己出配对码，且桌面无相机无法扫）。
                        : '配对需在桌面端「设置 → 登录安全」发起；'
                            '手机端仅负责扫码授权',
              ),
              trailing: devicePaired
                  ? TextButton(
                      onPressed: () => _unbindDevice(context),
                      child: const Text('解绑'),
                    )
                  : canPair
                      ? FilledButton.tonal(
                          onPressed: _startPairing,
                          child: const Text('配对'),
                        )
                      : null,
            ),
            const Divider(indent: 16, endIndent: 16),
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  '要求两端同网段；手机端需通过本机认证并确认才发送。'
                  '解绑后手机保管的密钥即刻失效。',
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _startPairing() async {
    if (!canPair) {
      return;
    }
    setState(() {
      _pairing = true;
      _pairError = null;
    });
    try {
      final invite =
          await ref.read(sessionProvider.notifier).beginTrustedDevicePairing();
      setState(() => _pairInvite = invite);
      final ok = await invite.listener.done;
      if (!mounted) {
        return;
      }
      if (ok) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('配对完成，手机已保管解锁密钥')),
        );
        setState(() {
          _pairing = false;
          _pairInvite = null;
        });
      } else {
        setState(() {
          _pairError = '配对未完成（超时或取消）';
          _pairInvite = null;
        });
      }
    } on Object catch (e) {
      if (mounted) {
        setState(() {
          _pairError = e.toString();
          _pairing = false;
        });
      }
    }
  }

  Future<void> _unbindDevice(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('解绑可信设备？'),
        content: const Text('解绑后扫码解锁不可用；手机端保管的解锁密钥即刻失效。'
            '如需再次使用，重新配对即可。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('解绑'),
          ),
        ],
      ),
    );
    if (confirmed != true) {
      return;
    }
    await ref.read(sessionProvider.notifier).unbindTrustedDevice();
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('可信设备已解绑')),
      );
    }
    if (mounted) {
      setState(() {});
    }
  }

  Future<void> _bindTotpFlow(BuildContext context) async {
    final session = ref.read(vaultSessionProvider).value;
    if (session == null) {
      return;
    }
    final secretUri = VaultSession.generateLoginTotpUri();
    final parsed = TotpService.parsePastedSecret(secretUri);
    final codeController = TextEditingController();
    final passwordController = TextEditingController();
    var obscurePassword = true;
    final bound = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: const Text('绑定登录二次验证'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: QrImageView(
                      data: secretUri,
                      size: 180,
                      backgroundColor: Colors.white,
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Center(child: SelectableText(secretUri)),
                const SizedBox(height: 4),
                Text(
                  '用任意标准验证器扫码（或把绑定码存为 Vaultly 手机端条目），'
                  '然后输入它显示的当前验证码与主密码确认。',
                  style: Theme.of(dialogContext).textTheme.bodySmall,
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: codeController,
                  keyboardType: TextInputType.number,
                  maxLength: 6,
                  decoration: const InputDecoration(
                    labelText: '当前验证码',
                    counterText: '',
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: passwordController,
                  obscureText: obscurePassword,
                  enableSuggestions: false,
                  autocorrect: false,
                  decoration: InputDecoration(
                    labelText: '主密码',
                    suffixIcon: IconButton(
                      icon: Icon(obscurePassword
                          ? Icons.visibility_off
                          : Icons.visibility),
                      onPressed: () => setDialogState(
                          () => obscurePassword = !obscurePassword),
                    ),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('绑定'),
            ),
          ],
        ),
      ),
    );
    if (bound != true) {
      return;
    }
    try {
      await session.bindLoginTotp(
        secretBase32: parsed.secretBase32,
        code: codeController.text,
        masterPassword: passwordController.text,
      );
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('登录二次验证已绑定')),
        );
      }
      if (mounted) {
        setState(() {});
      }
    } on Object catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('绑定失败：$e')),
        );
      }
    }
  }

  Future<void> _unbindTotp(BuildContext context) async {
    final session = ref.read(vaultSessionProvider).value;
    if (session == null) {
      return;
    }
    final codeController = TextEditingController();
    final passwordController = TextEditingController();
    var obscurePassword = true;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: const Text('解绑登录二次验证'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('需输入当前验证码与主密码确认。解绑后主密码解锁'
                  '不再要求验证码。'),
              const SizedBox(height: 12),
              TextField(
                controller: codeController,
                keyboardType: TextInputType.number,
                maxLength: 8,
                decoration: const InputDecoration(
                  labelText: '当前验证码',
                  counterText: '',
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: passwordController,
                obscureText: obscurePassword,
                enableSuggestions: false,
                autocorrect: false,
                decoration: InputDecoration(
                  labelText: '主密码',
                  suffixIcon: IconButton(
                    icon: Icon(obscurePassword
                        ? Icons.visibility_off
                        : Icons.visibility),
                    onPressed: () =>
                        setDialogState(() => obscurePassword = !obscurePassword),
                  ),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('解绑'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true) {
      return;
    }
    try {
      await session.unbindLoginTotp(
        code: codeController.text,
        masterPassword: passwordController.text,
      );
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('登录二次验证已解绑')),
        );
      }
      if (mounted) {
        setState(() {});
      }
    } on Object catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('解绑失败：$e')),
        );
      }
    }
  }
}

/// 桌面端登录安全入口可见性（移动端首期不展示绑定入口，features/0008）。
bool get loginSecurityEntryVisible => DesktopEnv.isDesktop;
