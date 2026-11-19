import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:shelf/shelf.dart' as shelf;
import 'package:shelf/shelf_io.dart' as shelf_io;

import 'trusted_device_protocol.dart';

/// 一次握手的业务结果（由回调产出）。
class HandshakeOutcome {
  const HandshakeOutcome.accept(this.responsePayload) : accepted = true;

  const HandshakeOutcome.reject()
      : accepted = false,
        responsePayload = null;

  final bool accepted;

  /// 回送给手机端的业务载荷（监听器负责加密）。
  final Map<String, Object?>? responsePayload;
}

/// 桌面端收到的握手请求（载荷已解密、挑战已校验通过后回调）。
class HandshakeRequest {
  const HandshakeRequest({
    required this.mode,
    required this.deviceId,
    required this.challenge,
    required this.inner,
    required this.sessionKey,
  });

  /// 'pair'（手机接收 RK 保管）/ 'unlock'（手机回送保管 RK）。
  final String mode;

  /// 桌面设备标识（请求回显）。
  final String deviceId;

  /// 回显的挑战（回调前已常数时间比对通过）。
  final String challenge;

  /// 业务载荷（解锁模式下含 rk 字段）。
  final Map<String, Object?> inner;

  /// 本会话协商密钥（回调方无需直接使用；保留给测试 / 扩展）。
  final List<int> sessionKey;
}

/// 桌面端一次性握手监听器（ADR 0014：配对与扫码解锁共用）。
///
/// 生命周期：
/// - [start] 绑定随机端口，构造含临时公钥与挑战的二维码 URI；
/// - 手机扫码 → 本机认证 + 确认 → POST 加密载荷 → 校验挑战与设备标识 →
///   业务回调产出应答（加密回送）→ 成功即关闭；
/// - 失败限次（[maxFailures]）/ 超时（[timeout]）/ [cancel] 亦关闭。
/// 单次会话：成功 / 关闭后 [done] 完成，实例不可复用。
class TrustedDeviceListener {
  TrustedDeviceListener({
    required this.pairing,
    required this.deviceId,
    required this.challenge,
    this.maxFailures = 3,
    this.timeout = const Duration(minutes: 2),
    this.onHandshake,
  });

  /// 会话模式：true = 配对（手机收 RK），false = 解锁（手机送回 RK）。
  final bool pairing;

  /// 桌面设备标识。
  final String deviceId;

  /// 一次性挑战（二维码 URI 与回显比对）。
  final String challenge;

  /// 最大失败次数（超限自动关闭，features/0008 安全边界）。
  final int maxFailures;

  /// 会话超时（无任何成功握手即关闭）。
  final Duration timeout;

  final Future<HandshakeOutcome> Function(HandshakeRequest request)?
      onHandshake;

  HttpServer? _server;
  Timer? _timer;
  int _failures = 0;
  bool _settled = false;

  final Completer<bool> _done = Completer<bool>();

  /// 桌面临时密钥对（start 时生成，随会话消亡）。
  SimpleKeyPair? _localKeyPair;

  /// 会话完成结果：true = 握手成功；false = 超时 / 失败限次 / 取消。
  Future<bool> get done => _done.future;

  bool get isRunning => _server != null;

  /// 实际绑定端口（未运行时 null）。
  int? get port => _server?.port;

  /// 启动监听并返回二维码 URI（[host] 为本机局域网 IPv4 地址）。
  Future<String> start(String host) async {
    if (_server != null) {
      throw StateError('握手监听器已在运行');
    }
    final (keyPair, pub) = await TrustedDeviceProtocol.newEphemeralKeyPair();
    _localKeyPair = keyPair;
    _server = await shelf_io.serve(_handler, InternetAddress.anyIPv4, 0,
        shared: false);
    _timer = Timer(timeout, () => _settle(false));
    return TrustedDeviceProtocol.buildUri(
      pairing: pairing,
      deviceId: deviceId,
      host: host,
      port: _server!.port,
      publicKey: pub,
      challenge: challenge,
    );
  }

  /// 取消会话（用户关闭二维码页等）。
  Future<void> cancel() async {
    _settle(false);
  }

  Future<void> _settle(bool success) async {
    if (_settled) {
      return;
    }
    _settled = true;
    _timer?.cancel();
    _timer = null;
    final server = _server;
    _server = null;
    _localKeyPair = null;
    if (server != null) {
      try {
        await server.close(force: true);
      } on Object catch (_) {
        // 端口释放失败不影响会话结果。
      }
    }
    if (!_done.isCompleted) {
      _done.complete(success);
    }
  }

  Future<shelf.Response> _handler(shelf.Request request) async {
    try {
      if (_settled || request.method != 'POST' ||
          request.url.path != TrustedDeviceProtocol.handshakePath) {
        return shelf.Response(404);
      }
      final body =
          await request.read().fold<String>('', (acc, s) => acc + utf8.decode(s, allowMalformed: true));
      Map<String, Object?> bodyJson;
      try {
        final decoded = jsonDecode(body);
        if (decoded is! Map<String, Object?>) {
          return shelf.Response(400);
        }
        bodyJson = decoded;
      } on FormatException {
        return shelf.Response(400);
      }
      if ((bodyJson['v'] as String?) != '${TrustedDeviceProtocol.version}') {
        return shelf.Response(400);
      }
      final expectedMode = pairing ? 'pair' : 'unlock';
      if ((bodyJson['mode'] as String?) != expectedMode) {
        return shelf.Response(400);
      }
      if ((bodyJson['did'] as String?) != deviceId) {
        return shelf.Response(400);
      }
      final pubB64 = bodyJson['pub'] as String?;
      final boxB64 = bodyJson['box'] as String?;
      if (pubB64 == null || boxB64 == null) {
        return shelf.Response(400);
      }
      final localKeyPair = _localKeyPair;
      if (localKeyPair == null) {
        return shelf.Response(500);
      }
      final peerPub = const Base64Decoder().convert(pubB64);
      final sessionKey = await TrustedDeviceProtocol.agreeSessionKey(
        localKeyPair,
        peerPub,
      );
      Map<String, Object?> inner;
      try {
        inner = await TrustedDeviceProtocol.openPayload(sessionKey, boxB64);
      } on Object catch (_) {
        _failures += 1;
        if (_failures >= maxFailures) {
          // 延迟结算：先让 403 响应送达再关端口（提前 close 会截断连接）。
          // 事件队列延迟：等待 shelf 把响应写出后再关端口（微任务仍会
          // 抢在响应写出前执行，导致连接被截断）。
          unawaited(Future<void>.delayed(const Duration(milliseconds: 50), () => _settle(false)));
        }
        return shelf.Response(403);
      }
      // 挑战回显校验（常数时间）：解密通过即证密钥协商成立，回显不符判重放。
      if (!TrustedDeviceProtocol.challengeMatches(
        challenge,
        inner['challenge'] as String? ?? '',
      )) {
        _failures += 1;
        if (_failures >= maxFailures) {
          // 事件队列延迟：等待 shelf 把响应写出后再关端口（微任务仍会
          // 抢在响应写出前执行，导致连接被截断）。
          unawaited(Future<void>.delayed(const Duration(milliseconds: 50), () => _settle(false)));
        }
        return shelf.Response(403);
      }
      final handler = onHandshake;
      HandshakeOutcome outcome = const HandshakeOutcome.accept({});
      if (handler != null) {
        outcome = await handler(HandshakeRequest(
          mode: expectedMode,
          deviceId: deviceId,
          challenge: challenge,
          inner: inner,
          sessionKey: sessionKey,
        ));
      }
      if (!outcome.accepted) {
        _failures += 1;
        if (_failures >= maxFailures) {
          // 事件队列延迟：等待 shelf 把响应写出后再关端口（微任务仍会
          // 抢在响应写出前执行，导致连接被截断）。
          unawaited(Future<void>.delayed(const Duration(milliseconds: 50), () => _settle(false)));
        }
        return shelf.Response(403);
      }
      // 成功：加密回送业务载荷；响应送达后结算会话（一次性，端口关闭
      // 必须晚于响应写出，否则连接被截断）。
      final responsePayload = outcome.responsePayload ?? const {};
      final box = await TrustedDeviceProtocol.sealPayload(
        sessionKey,
        responsePayload,
      );
      // 事件队列延迟：等待响应写出后再结算（同上，微任务会截断连接）。
      unawaited(Future<void>.delayed(const Duration(milliseconds: 50), () => _settle(true)));
      return shelf.Response(
        200,
        body: jsonEncode({'box': box}),
        headers: {'Content-Type': 'application/json; charset=utf-8'},
      );
    } on Object catch (_) {
      // 任何异常一律以 400 响应，不泄露内部细节。
      return shelf.Response(400);
    }
  }
}

/// 本机局域网 IPv4 地址探测（非回环；优先 wlan / en 接口，与局域网同步
/// 服务同一口径）。
Future<String> lanIpv4Address() async {
  final interfaces = await NetworkInterface.list(
    type: InternetAddressType.IPv4,
    includeLoopback: false,
  );
  for (final itf in interfaces) {
    if (itf.name.toLowerCase().startsWith('wlan') ||
        itf.name.toLowerCase().startsWith('en')) {
      return itf.addresses.first.address;
    }
  }
  if (interfaces.isNotEmpty) {
    return interfaces.first.addresses.first.address;
  }
  return InternetAddress.loopbackIPv4.address;
}
