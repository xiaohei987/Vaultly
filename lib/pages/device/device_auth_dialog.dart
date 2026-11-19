import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../services/crypto/cipher.dart';
import '../../services/trusted_device/trusted_device_phone_service.dart';
import '../../services/trusted_device/trusted_device_protocol.dart';
import '../../state/providers.dart';

/// 手机端可信设备授权确认对话框（ADR 0014）。
///
/// 扫码分流进入：展示桌面设备标识与会话类型，要求两步前置——
/// 1. 本机生物识别 / 密码认证（`authenticate` 通道）；
/// 2. 用户显式确认。
/// 缺一不发送。确认后执行配对 / 解锁握手并保存 / 回送 RK。
///
/// 返回是否执行成功（取消 / 失败返回 false，调用方提示）。
class DeviceAuthDialog extends ConsumerStatefulWidget {
  const DeviceAuthDialog({super.key, required this.uri});

  final DeviceUri uri;

  /// 便捷入口：分流后弹出确认框并执行完整会话流程。
  static Future<bool> run(BuildContext context, WidgetRef ref, DeviceUri uri) async {
    final result = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => DeviceAuthDialog(uri: uri),
    );
    return result ?? false;
  }

  @override
  ConsumerState<DeviceAuthDialog> createState() => _DeviceAuthDialogState();
}

class _DeviceAuthDialogState extends ConsumerState<DeviceAuthDialog> {
  bool _authenticated = false;
  bool _busy = false;
  String? _error;

  Future<void> _authenticate() async {
    final ok = await ref
        .read(platformGatewayProvider)
        .authenticate(reason: '授权 Vaultly 桌面端，请验证本机身份');
    setState(() {
      _authenticated = ok;
      if (!ok) {
        _error = '本机认证未通过';
      }
    });
  }

  Future<void> _confirm() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final service = TrustedDevicePhoneService(
        platform: ref.read(platformGatewayProvider),
      );
      if (widget.uri.pairing) {
        // 配对：接收 RK 并保管（桌面已在本机认证后发起）。
        final payload = await service.runPairing(widget.uri);
        final rkB64 = payload['rk'];
        if (rkB64 is! String) {
          throw const CipherException('配对载荷缺少解锁密钥');
        }
        await service.saveRk(widget.uri.deviceId, base64Decode(rkB64));
      } else {
        // 解锁：读出保管 RK 加密回送。
        await service.runUnlock(widget.uri);
      }
      if (!mounted) {
        return;
      }
      Navigator.of(context).pop(true);
    } on Object catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = e.toString();
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final shortId = widget.uri.deviceId.length >= 8
        ? widget.uri.deviceId.substring(0, 8)
        : widget.uri.deviceId;
    return AlertDialog(
      title: Text(widget.uri.pairing ? '配对可信设备' : '授权桌面解锁'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            widget.uri.pairing
                ? '桌面设备 $shortId 请求把解锁密钥交由本机保管。保管后可在桌面锁定页扫码直接解锁。'
                : '桌面设备 $shortId 请求取回解锁密钥以进入账号库。',
            style: theme.textTheme.bodyMedium,
          ),
          const SizedBox(height: 12),
          Text(
            '仅在同网段可信环境操作；确认前需通过本机认证。',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(
              _error!,
              style: TextStyle(color: theme.colorScheme.error),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(false),
          child: const Text('取消'),
        ),
        if (!_authenticated)
          FilledButton(
            onPressed: _busy ? null : _authenticate,
            child: const Text('本机认证'),
          )
        else
          FilledButton(
            onPressed: _busy ? null : _confirm,
            child: Text(_busy ? '正在与桌面通信…' : '确认授权'),
          ),
      ],
    );
  }
}
