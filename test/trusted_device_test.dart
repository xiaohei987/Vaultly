import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:vaultly/services/crypto/cipher.dart';
import 'package:vaultly/services/trusted_device/trusted_device_listener.dart';
import 'package:vaultly/services/trusted_device/trusted_device_protocol.dart';

/// 可信设备握手协议（ADR 0014 决策二）单测：URI 构造与解析、X25519 会话
/// 密钥协商往返（两端各自派生同值）、载荷加解密往返、一次性监听器挑战
/// 防重放与失败限次。
void main() {
  group('二维码 URI', () {
    test('构造 → 解析往返（配对 / 解锁）', () async {
      final (_, pub) = await TrustedDeviceProtocol.newEphemeralKeyPair();
      final challenge = TrustedDeviceProtocol.newChallenge();
      final deviceId = TrustedDeviceProtocol.newDeviceId();
      final uri = TrustedDeviceProtocol.buildUri(
        pairing: true,
        deviceId: deviceId,
        host: '192.168.1.20',
        port: 51234,
        publicKey: pub,
        challenge: challenge,
      );
      final parsed = TrustedDeviceProtocol.parseDeviceUri(uri);
      expect(parsed, isNotNull);
      expect(parsed!.pairing, isTrue);
      expect(parsed.deviceId, deviceId);
      expect(parsed.host, '192.168.1.20');
      expect(parsed.port, 51234);
      expect(parsed.publicKey, pub);
      expect(parsed.challenge, challenge);

      final unlockUri = TrustedDeviceProtocol.buildUri(
        pairing: false,
        deviceId: deviceId,
        host: '192.168.1.20',
        port: 51235,
        publicKey: pub,
        challenge: challenge,
      );
      expect(TrustedDeviceProtocol.parseDeviceUri(unlockUri)!.pairing, isFalse);
    });

    test('非协议 URI / 参数残缺拒绝', () {
      expect(TrustedDeviceProtocol.parseDeviceUri('https://example.com'), isNull);
      expect(TrustedDeviceProtocol.parseDeviceUri('otpauth://totp/x'), isNull);
      expect(
        TrustedDeviceProtocol.parseDeviceUri('vaultly://device/pair?v=1'),
        isNull,
      );
      expect(TrustedDeviceProtocol.isDeviceUri('vaultly://device/pair?v=1'),
          isFalse);
    });

    test('形似配对码但校验失败可识别（不再静默回落 TOTP 预填）', () {
      // 缺陷基线（changes/0037）：识别截断 / 参数缺失的配对码过去被当作
      // 普通 TOTP 文本预填新增条目页；分流层须将其判为「形似配对码」显式报错。
      const truncated = 'vaultly://device/pair?v=1&did=abc&host=192.168.1.20';
      expect(TrustedDeviceProtocol.parseDeviceUri(truncated), isNull,
          reason: '参数残缺校验必须失败');
      expect(TrustedDeviceProtocol.looksLikeDeviceUri(truncated), isTrue,
          reason: '形似配对码须显式报错而非静默回落');
      // 路径不在协议内仍属本协议家族（scheme/host 匹配）。
      expect(TrustedDeviceProtocol.looksLikeDeviceUri('vaultly://device/x?a=b'),
          isTrue);
      expect(
          TrustedDeviceProtocol.looksLikeDeviceUri(
              'vaultly://device/pair?v=1'),
          isTrue);
      // 空 pub（识别截断常见形态）：解析拒绝（长度校验），分流层判形似报错。
      const emptyPub =
          'vaultly://device/pair?v=1&host=192.168.1.20&port=1&ch=ab&pub=';
      expect(TrustedDeviceProtocol.parseDeviceUri(emptyPub), isNull);
      expect(TrustedDeviceProtocol.looksLikeDeviceUri(emptyPub), isTrue);
      // 完全无关文本（含 otpauth / vlyx）不判为配对码。
      expect(TrustedDeviceProtocol.looksLikeDeviceUri('otpauth://totp/x'),
          isFalse);
      expect(
          TrustedDeviceProtocol.looksLikeDeviceUri('vlyx://export/v1?d=xx'),
          isFalse);
      expect(TrustedDeviceProtocol.looksLikeDeviceUri('hello world'), isFalse);
      // 合法配对码两者同时成立（分流顺序：先 parse 成功进授权，不落报错）。
      final valid = TrustedDeviceProtocol.buildUri(
        pairing: true,
        deviceId: TrustedDeviceProtocol.newDeviceId(),
        host: '192.168.1.20',
        port: 51234,
        publicKey: List<int>.filled(32, 1),
        challenge: TrustedDeviceProtocol.newChallenge(),
      );
      expect(TrustedDeviceProtocol.parseDeviceUri(valid), isNotNull);
      expect(TrustedDeviceProtocol.looksLikeDeviceUri(valid), isTrue);
    });
  });

  group('X25519 会话密钥与载荷', () {
    test('两端各自协商出同一会话密钥（HKDF 域分隔）', () async {
      final (deskPair, deskPub) = await TrustedDeviceProtocol.newEphemeralKeyPair();
      final (phonePair, phonePub) = await TrustedDeviceProtocol.newEphemeralKeyPair();
      final deskKey = await TrustedDeviceProtocol.agreeSessionKey(deskPair, phonePub);
      final phoneKey = await TrustedDeviceProtocol.agreeSessionKey(phonePair, deskPub);
      expect(deskKey, phoneKey);
      expect(deskKey.length, 32);
    });

    test('载荷加解密往返；密钥不符抛 CipherException', () async {
      final (aPair, aPub) = await TrustedDeviceProtocol.newEphemeralKeyPair();
      final (bPair, bPub) = await TrustedDeviceProtocol.newEphemeralKeyPair();
      final keyA = await TrustedDeviceProtocol.agreeSessionKey(aPair, bPub);
      final keyB = await TrustedDeviceProtocol.agreeSessionKey(bPair, aPub);
      final payload = {'mode': 'unlock', 'rk': 'AAECAw=='};
      final box = await TrustedDeviceProtocol.sealPayload(keyA, payload);
      final opened = await TrustedDeviceProtocol.openPayload(keyB, box);
      expect(opened, payload);
      // 错误密钥解不开。
      final (cPair, cPub) = await TrustedDeviceProtocol.newEphemeralKeyPair();
      final keyC = await TrustedDeviceProtocol.agreeSessionKey(cPair, cPub);
      await expectLater(
        TrustedDeviceProtocol.openPayload(keyC, box),
        throwsA(isA<CipherException>()),
      );
    });

    test('挑战常数时间比较', () {
      expect(
        TrustedDeviceProtocol.challengeMatches('abc123', 'abc123'),
        isTrue,
      );
      expect(
        TrustedDeviceProtocol.challengeMatches('abc123', 'abc124'),
        isFalse,
      );
      expect(
        TrustedDeviceProtocol.challengeMatches('abc', 'abcd'),
        isFalse,
      );
    });
  });

  group('一次性握手监听器', () {
    test('正确挑战与载荷：握手成功、会话一次性关闭', () async {
      final challenge = TrustedDeviceProtocol.newChallenge();
      final deviceId = TrustedDeviceProtocol.newDeviceId();
      final listener = TrustedDeviceListener(
        pairing: false,
        deviceId: deviceId,
        challenge: challenge,
        onHandshake: (request) async {
          expect(request.mode, 'unlock');
          expect(request.inner['rk'], 'AAECAw==');
          return const HandshakeOutcome.accept({'ok': true});
        },
      );
      final uri = await listener.start('127.0.0.1');
      final parsed = TrustedDeviceProtocol.parseDeviceUri(uri)!;

      // 手机端模拟：临时密钥 + 加密载荷（公钥来自监听器 URI）。
      final (phonePair, phonePub) = await TrustedDeviceProtocol.newEphemeralKeyPair();
      final sessionKey =
          await TrustedDeviceProtocol.agreeSessionKey(phonePair, parsed.publicKey);
      final body = await TrustedDeviceProtocol.buildHandshakeBody(
        phonePublicKey: phonePub,
        mode: 'unlock',
        deviceId: deviceId,
        challenge: challenge,
        sessionKey: sessionKey,
        inner: {'rk': 'AAECAw=='},
      );
      final response = await _post(parsed, body);
      expect(response['box'], isNotNull);
      final ok = await listener.done;
      expect(ok, isTrue, reason: '成功即结算');
      expect(listener.isRunning, isFalse);
    });

    test('错误挑战（重放）拒绝；失败限次自动关闭', () async {
      final challenge = TrustedDeviceProtocol.newChallenge();
      final deviceId = TrustedDeviceProtocol.newDeviceId();
      final listener = TrustedDeviceListener(
        pairing: false,
        deviceId: deviceId,
        challenge: challenge,
        maxFailures: 2,
      );
      final uri = await listener.start('127.0.0.1');
      final parsed = TrustedDeviceProtocol.parseDeviceUri(uri)!;

      final (phonePair, phonePub) = await TrustedDeviceProtocol.newEphemeralKeyPair();
      final sessionKey =
          await TrustedDeviceProtocol.agreeSessionKey(phonePair, parsed.publicKey);

      // 用旧挑战伪造载荷（重放）。
      final staleBody = await TrustedDeviceProtocol.buildHandshakeBody(
        phonePublicKey: phonePub,
        mode: 'unlock',
        deviceId: deviceId,
        challenge: 'deadbeef',
        sessionKey: sessionKey,
        inner: {'rk': 'AAECAw=='},
      );
      final status1 = await _postStatus(parsed, staleBody);
      expect(status1, 403);

      // 第二次失败达限次：会话自动关闭。
      final status2 = await _postStatus(parsed, staleBody);
      expect(status2, 403);
      final ok = await listener.done;
      expect(ok, isFalse, reason: '失败限次关闭');
      expect(listener.isRunning, isFalse);
    });

    test('cancel 关闭会话', () async {
      final listener = TrustedDeviceListener(
        pairing: true,
        deviceId: TrustedDeviceProtocol.newDeviceId(),
        challenge: TrustedDeviceProtocol.newChallenge(),
      );
      await listener.start('127.0.0.1');
      await listener.cancel();
      expect(await listener.done, isFalse);
    });
  });

  group('局域网地址探测', () {
    test('返回非空地址（无网络环境回退回环）', () async {
      final addr = await lanIpv4Address();
      expect(addr, isNotEmpty);
    });
  });
}

Future<Map<String, Object?>> _post(
  dynamic parsed,
  Map<String, Object?> body,
) async {
  final client = HttpClient();
  try {
    final req = await client.postUrl(
      Uri.parse('http://${parsed.host}:${parsed.port}/'
          '${TrustedDeviceProtocol.handshakePath}'),
    );
    req.headers.contentType = ContentType.json;
    req.write(jsonEncode(body));
    final res = await req.close();
    expect(res.statusCode, 200);
    final text = await res.transform(utf8.decoder).join();
    return (jsonDecode(text) as Map).cast<String, Object?>();
  } finally {
    client.close(force: true);
  }
}

Future<int> _postStatus(
  dynamic parsed,
  Map<String, Object?> body,
) async {
  final client = HttpClient();
  try {
    final req = await client.postUrl(
      Uri.parse('http://${parsed.host}:${parsed.port}/'
          '${TrustedDeviceProtocol.handshakePath}'),
    );
    req.headers.contentType = ContentType.json;
    req.write(jsonEncode(body));
    final res = await req.close();
    await res.drain<void>();
    return res.statusCode;
  } finally {
    client.close(force: true);
  }
}
