import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import '../crypto/cipher.dart';

/// 可信设备扫码解锁 / 配对协议（ADR 0014 决策二，详见 interfaces/0003）。
///
/// 二维码 URI 结构：
/// - 配对：`vaultly://device/pair?v=1&did=设备ID&host=IP&port=端口
///   &pub=桌面临时X25519公钥b64&ch=一次性挑战hex`
/// - 解锁：`vaultly://device/unlock?...`（参数同构）
///
/// 握手载荷：手机端生成临时 X25519 密钥对，与桌面公钥协商共享密钥
/// （X25519 + HKDF-SHA256），以 AES-256-GCM 加密 JSON 载荷回送
/// （box = nonce(12) + ciphertext + mac，整体 base64）。挑战一次性、
/// 监听器一次性（成功 / 超时 / 失败限次即关闭）。
class TrustedDeviceProtocol {
  TrustedDeviceProtocol._();

  static const String scheme = 'vaultly';
  static const String pairHost = 'device';
  static const String pairPath = 'pair';
  static const String unlockPath = 'unlock';

  /// 协议版本。
  static const int version = 1;

  /// 握手 HTTP 端点路径（桌面一次性监听器接收）。
  static const String handshakePath = 'vaultly-handshake';

  /// HKDF 盐（应用域分隔；共享密钥本身每会话临时生成）。
  static final List<int> _hkdfSalt = utf8.encode('vaultly-device-handshake-v1');

  static final X25519 _x25519 = X25519();
  static final Hkdf _hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);

  static final Random _random = Random.secure();
  static final CipherService _cipher = CipherService();

  /// 生成随机设备标识（16 字节 hex，非敏感）。
  static String newDeviceId() => _randomBytes(16).map((b) => b.toRadixString(16).padLeft(2, '0')).join();

  /// 生成一次性挑战（32 字节 hex）。
  static String newChallenge() => _randomBytes(32).map((b) => b.toRadixString(16).padLeft(2, '0')).join();

  /// 生成临时 X25519 密钥对。返回 (SimpleKeyPair, 公钥原始字节)。
  static Future<(SimpleKeyPair, List<int>)> newEphemeralKeyPair() async {
    final keyPair = await _x25519.newKeyPair();
    final pub = await keyPair.extractPublicKey();
    return (keyPair, pub.bytes);
  }

  /// 与对端公钥协商 AES-256 会话密钥（X25519 + HKDF-SHA256）。
  static Future<Uint8List> agreeSessionKey(
    SimpleKeyPair localKeyPair,
    List<int> peerPublicKey,
  ) async {
    final shared = await _x25519.sharedSecretKey(
      keyPair: localKeyPair,
      remotePublicKey: SimplePublicKey(
        Uint8List.fromList(peerPublicKey),
        type: KeyPairType.x25519,
      ),
    );
    final key = await _hkdf.deriveKey(
      secretKey: shared,
      nonce: _hkdfSalt,
    );
    final bytes = await key.extractBytes();
    return Uint8List.fromList(bytes);
  }

  /// 以会话密钥加密 JSON 载荷 → base64 box（nonce + ciphertext + mac）。
  static Future<String> sealPayload(
    List<int> key,
    Map<String, Object?> payload,
  ) async {
    final box = await _cipher.encrypt(utf8.encode(jsonEncode(payload)), key);
    final bytes = BytesBuilder();
    bytes.add(box.nonce);
    bytes.add(box.cipherText);
    bytes.add(box.mac);
    return base64Encode(bytes.takeBytes());
  }

  /// 解开对端 box；密钥不符 / 数据损坏抛 [CipherException]。
  static Future<Map<String, Object?>> openPayload(
    List<int> key,
    String boxB64,
  ) async {
    final bytes = base64Decode(boxB64);
    if (bytes.length <= CipherService.nonceLength + 16) {
      throw const CipherException('握手载荷损坏');
    }
    final box = EncryptedBox(
      nonce: bytes.sublist(0, CipherService.nonceLength),
      cipherText: bytes.sublist(
        CipherService.nonceLength,
        bytes.length - 16,
      ),
      mac: bytes.sublist(bytes.length - 16),
    );
    final plain = await _cipher.decrypt(box, key);
    final decoded = jsonDecode(utf8.decode(plain));
    if (decoded is! Map<String, Object?>) {
      throw const CipherException('握手载荷格式错误');
    }
    return decoded;
  }

  /// 构造桌面端二维码 URI（配对 / 解锁共用结构）。
  static String buildUri({
    required bool pairing,
    required String deviceId,
    required String host,
    required int port,
    required List<int> publicKey,
    required String challenge,
  }) {
    final query = Uri(queryParameters: {
      'v': '$version',
      'did': deviceId,
      'host': host,
      'port': '$port',
      'pub': base64Encode(publicKey),
      'ch': challenge,
    }).query;
    return '$scheme://$pairHost/${pairing ? pairPath : unlockPath}?$query';
  }

  /// 是否为可信设备 URI（配对或解锁）。
  static bool isDeviceUri(String text) => parseDeviceUri(text) != null;

  /// 是否形似本协议配对码（scheme / host 匹配，不校验参数完整性）。
  ///
  /// 分流层用：形似但 [parseDeviceUri] 校验失败（截断 / 参数缺失）的文本
  /// 必须显式报错，而不是静默当作 TOTP 预填（changes/0037）。
  static bool looksLikeDeviceUri(String text) {
    final uri = Uri.tryParse(text.trim());
    return uri != null && uri.scheme == scheme && uri.host == pairHost;
  }

  /// 解析扫码得到的 URI；非本协议返回 null。
  static DeviceUri? parseDeviceUri(String text) {
    final uri = Uri.tryParse(text.trim());
    if (uri == null || uri.scheme != scheme || uri.host != pairHost) {
      return null;
    }
    final pairing = uri.path == '/$pairPath';
    final unlocking = uri.path == '/$unlockPath';
    if (!pairing && !unlocking) {
      return null;
    }
    final q = uri.queryParameters;
    final version = int.tryParse(q['v'] ?? '');
    final host = q['host'] ?? '';
    final port = int.tryParse(q['port'] ?? '');
    final challenge = q['ch'] ?? '';
    final pubB64 = q['pub'] ?? '';
    List<int>? pub;
    try {
      pub = base64Decode(pubB64);
    } on FormatException {
      pub = null;
    }
    // 临时公钥恒为 32 字节（RFC 7748 X25519）；空串 base64Decode 不抛错，
    // 须按长度显式拒绝，否则截断码会漏过校验、失败延迟到握手环节。
    if (version != version1 || host.isEmpty || port == null ||
        port <= 0 || port > 65535 || challenge.isEmpty ||
        pub == null || pub.length != 32) {
      return null;
    }
    return DeviceUri(
      pairing: pairing,
      deviceId: q['did'] ?? '',
      host: host,
      port: port,
      publicKey: pub,
      challenge: challenge,
    );
  }

  /// 手机端构造握手请求体（配对 / 解锁共用）。
  /// [inner] 为加密载荷内的业务字段（配对含挑战回显；解锁另含 rk）。
  static Future<Map<String, Object?>> buildHandshakeBody({
    required List<int> phonePublicKey,
    required String mode,
    required String deviceId,
    required String challenge,
    required List<int> sessionKey,
    Map<String, Object?> inner = const {},
  }) async {
    return {
      'v': '$version',
      'mode': mode,
      'did': deviceId,
      'pub': base64Encode(phonePublicKey),
      'box': await sealPayload(sessionKey, {
        'mode': mode,
        'did': deviceId,
        'challenge': challenge,
        ...inner,
      }),
    };
  }

  /// 挑战比较（常数时间，防时序侧信道）。
  static bool challengeMatches(String expected, String provided) {
    final a = utf8.encode(expected);
    final b = utf8.encode(provided);
    var diff = a.length ^ b.length;
    final n = a.length < b.length ? a.length : b.length;
    for (var i = 0; i < n; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }

  static List<int> _randomBytes(int length) {
    final bytes = Uint8List(length);
    for (var i = 0; i < length; i++) {
      bytes[i] = _random.nextInt(256);
    }
    return bytes;
  }
}

/// 协议版本值（buildUri / parseDeviceUri 用，避免与常量名 version 遮蔽）。
const int version1 = 1;

/// 解析结果（二维码 URI 的结构化形态）。
class DeviceUri {
  const DeviceUri({
    required this.pairing,
    required this.deviceId,
    required this.host,
    required this.port,
    required this.publicKey,
    required this.challenge,
  });

  /// true = 配对会话（手机接收 RK 保管）；false = 解锁会话（手机回送 RK）。
  final bool pairing;

  /// 桌面设备标识（手机据此索引保管的 RK）。
  final String deviceId;

  /// 桌面局域网地址与端口。
  final String host;
  final int port;

  /// 桌面临时 X25519 公钥（本次会话用，用完即弃）。
  final List<int> publicKey;

  /// 一次性挑战（回显防重放）。
  final String challenge;
}
