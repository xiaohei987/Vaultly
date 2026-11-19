import 'dart:convert';
import 'dart:io';

import '../crypto/cipher.dart';
import '../platform/platform_channels.dart';
import 'trusted_device_protocol.dart';

/// 手机端可信设备会话执行器（ADR 0014 决策二手机侧）。
///
/// 配对（pair）：扫码 → 本机认证 + 确认 → 与桌面协商会话密钥 → 接收
/// RK → 经平台安全存储保管（键 `vaultly.device.<did>.rk`）。
/// 解锁（unlock）：扫码 → 本机认证 + 确认 → 读出保管 RK → 加密回送
/// 桌面 → 完成解锁。
/// 全部使用既有通道方法（scanQrCode / authenticate / secureWrite /
/// secureRead），无新增通道方法、无新 pub 依赖。
class TrustedDevicePhoneService {
  TrustedDevicePhoneService({required this.platform});

  final PlatformGateway platform;

  /// 单条保管 RK 的安全存储键。
  static String storageKey(String deviceId) =>
      'vaultly.device.$deviceId.rk';

  /// 执行配对会话：返回桌面应答载荷（{'ok': true}）。
  /// 本机认证被拒抛 [StateError]；握手失败抛 [CipherException]。
  Future<Map<String, Object?>> runPairing(DeviceUri uri) async {
    return _run(uri, (sessionKey, phonePub) async {
      final body = await TrustedDeviceProtocol.buildHandshakeBody(
        phonePublicKey: phonePub,
        mode: 'pair',
        deviceId: uri.deviceId,
        challenge: uri.challenge,
        sessionKey: sessionKey,
      );
      final response = await _postHandshake(uri, body);
      final box = response['box'] as String?;
      if (box == null) {
        throw const CipherException('配对响应缺少载荷');
      }
      final payload = await TrustedDeviceProtocol.openPayload(sessionKey, box);
      if (payload['ok'] != true) {
        throw const CipherException('桌面端拒绝配对');
      }
      return payload;
    });
  }

  /// 执行解锁会话：读出保管 RK 加密回送，返回桌面应答。
  Future<Map<String, Object?>> runUnlock(DeviceUri uri) async {
    final stored = await platform.secureRead(storageKey(uri.deviceId));
    if (stored == null) {
      throw StateError('本机未保管该设备（$uri.deviceId）的解锁密钥');
    }
    return _run(uri, (sessionKey, phonePub) async {
      final body = await TrustedDeviceProtocol.buildHandshakeBody(
        phonePublicKey: phonePub,
        mode: 'unlock',
        deviceId: uri.deviceId,
        challenge: uri.challenge,
        sessionKey: sessionKey,
        inner: {'rk': base64Encode(stored)},
      );
      final response = await _postHandshake(uri, body);
      final box = response['box'] as String?;
      if (box == null) {
        throw const CipherException('解锁响应缺少载荷');
      }
      final payload = await TrustedDeviceProtocol.openPayload(sessionKey, box);
      if (payload['ok'] != true) {
        throw const CipherException('桌面端拒绝授权');
      }
      return payload;
    });
  }

  /// 桌面确认配对成功后，把 RK 存入本机安全存储（配对流程末步）。
  Future<void> saveRk(String deviceId, List<int> rk) async {
    await platform.secureWrite(storageKey(deviceId), rk);
  }

  Future<Map<String, Object?>> _run(
    DeviceUri uri,
    Future<Map<String, Object?>> Function(List<int> sessionKey,
            List<int> phonePublicKey)
        action,
  ) async {
    final (phoneKeyPair, phonePub) =
        await TrustedDeviceProtocol.newEphemeralKeyPair();
    final sessionKey = await TrustedDeviceProtocol.agreeSessionKey(
      phoneKeyPair,
      uri.publicKey,
    );
    return action(sessionKey, phonePub);
  }

  /// 握手 HTTP POST（一次性会话端点）。
  static Future<Map<String, Object?>> _postHandshake(
    DeviceUri uri,
    Map<String, Object?> body,
  ) async {
    final client = HttpClient();
    try {
      final request = await client.postUrl(
        Uri.parse('http://${uri.host}:${uri.port}/'
            '${TrustedDeviceProtocol.handshakePath}'),
      );
      request.headers.contentType = ContentType.json;
      request.write(jsonEncode(body));
      final response = await request.close();
      if (response.statusCode != 200) {
        throw CipherException('握手被拒绝（HTTP ${response.statusCode}）');
      }
      final text = await response.transform(utf8.decoder).join();
      final decoded = jsonDecode(text);
      if (decoded is! Map<String, Object?>) {
        throw const CipherException('握手响应格式错误');
      }
      return decoded;
    } finally {
      client.close(force: true);
    }
  }
}
