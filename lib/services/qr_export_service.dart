import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import '../models/vault_models.dart';
import 'crypto/cipher.dart';
import 'crypto/kdf.dart';

/// 二维码导出协议 v1（features/0005，设计依据 ADR 0010 方案 C）。
///
/// 码内载荷：`vlyx://export/v1?d=<base64url(版本 + S + T + expiresAt + nonce + 密文 + mac)>`。
/// - 会话建立：S 为随机会话盐；`X = Argon2id(主密码, S)` 缓存于会话内存；
/// - 每次轮换：`WK = HKDF-SHA256(X, salt = T, info = "vaultly-qr-export-v1")`；
/// - 明文：全部活动条目的裁剪 JSON（含 v / t / exp 元数据，随 GCM 覆盖）经 zlib 压缩；
/// - 码内不含任何密钥，仅含盐、时间戳与密文；接收端以导出方主密码解密。
///
/// 密钥纪律：X 仅会话内存持有，销毁时清零；协议产物与派生过程不写日志。
class QrExportSession {
  QrExportSession({
    this.kdf = const KdfService(),
    CipherService? cipher,
    this.validSeconds = 120,
  }) : _cipher = cipher ?? CipherService();

  static const int protocolVersion = 1;
  static const String uriPrefix = 'vlyx://export/v1?d=';
  static const String infoString = 'vaultly-qr-export-v1';

  /// 会话盐长度（与库盐同规格，ADR 0004）。
  static const int saltLength = 16;

  /// 二进制头部长度：版本(1) + S(16) + T(8) + expiresAt(8) + nonce(12)。
  static const int headerLength = 45;

  /// 单码容量阈值（features/0005 待定项决策）：二进制载荷 ≤ 2160 字节。
  /// 2160B 经 base64url 膨胀 + URI 前缀后约 2.9KB，留出 QR Version 40-L
  /// 字节容量（2953B）的安全余量；超限一律引导改用备份文件导出（非目标：分包）。
  static const int maxPayloadBytes = 2160;

  /// 会话有效时长（秒），即轮换周期与码内 expiresAt 偏移。
  final int validSeconds;

  /// Argon2id 参数载体（测试以小参数加速，生产沿用 ADR 0004 基线）。
  final KdfService kdf;

  final CipherService _cipher;

  Uint8List? _x;
  List<int>? _salt;

  bool get isActive => _x != null;

  /// 会话建立：生成随机会话盐 S 并派生 X（Argon2id，约 0.5–1s，UI 呈 loading）。
  /// 重复调用覆盖旧派生值。
  Future<void> establish(String masterPassword) async {
    destroy();
    final salt = _randomBytes(saltLength);
    final x = await kdf.deriveKey(masterPassword, salt);
    _salt = salt;
    _x = x;
  }

  /// 销毁会话：派生中间值 X 清零丢弃（离页 / 切后台 / 锁定即调用）。
  void destroy() {
    _zeroFill(_x);
    _x = null;
    _salt = null;
  }

  /// 生成当前时刻的整码 URI（T = now，expiresAt = T + validSeconds）。
  /// 超出单码容量抛 [QrExportCapacityException]；会话未建立抛 [StateError]。
  Future<String> buildUri(List<AccountEntry> entries, {int? nowMs}) async {
    final payload = await buildPayload(entries, nowMs: nowMs);
    return encodeUri(payload);
  }

  /// 生成当前时刻的二进制载荷（轮换 = 重跑本方法：新 T / 新 nonce / 重派生 WK）。
  Future<Uint8List> buildPayload(List<AccountEntry> entries, {int? nowMs}) async {
    final x = _x;
    final salt = _salt;
    if (x == null || salt == null) {
      throw StateError('导出会话未建立');
    }
    final tSeconds = (nowMs ?? DateTime.now().millisecondsSinceEpoch) ~/ 1000;
    final expiresAt = tSeconds + validSeconds;
    final wrapKey = await deriveWrapKey(x, tSeconds);
    final compressed = ZLibCodec().encode(utf8.encode(_plainJson(entries, tSeconds, expiresAt)));
    final box = await _cipher.encrypt(compressed, wrapKey);
    final payload = BytesBuilder()
      ..addByte(protocolVersion)
      ..add(salt)
      ..add(u64be(tSeconds))
      ..add(u64be(expiresAt))
      ..add(box.nonce)
      ..add(box.cipherText)
      ..add(box.mac);
    final bytes = payload.toBytes();
    if (bytes.length > maxPayloadBytes) {
      throw const QrExportCapacityException();
    }
    return bytes;
  }

  /// 裁剪明文 JSON（features/0005 字段约定）：保留凭据与展示字段，
  /// 不含 id / categoryId / tagIds / 密码历史 / deletedAt；
  /// v / t / exp 元数据随明文受 GCM 完整性覆盖，解密后与头部一致性校验。
  String _plainJson(List<AccountEntry> entries, int tSeconds, int expiresAt) {
    return jsonEncode({
      'v': protocolVersion,
      't': tSeconds,
      'exp': expiresAt,
      'entries': entries.map(cropEntry).toList(),
    });
  }
}

/// 二进制载荷 → 协议 URI（features/0005 载荷形态）。
String encodeUri(List<int> payload) {
  return '${QrExportSession.uriPrefix}${b64UrlEncode(payload)}';
}

/// 派生轮换密钥：`WK = HKDF-SHA256(X, salt = T, info)`。
/// T 为本次生成的 unix 秒，作为 HKDF 盐使每次轮换得到不同密钥。
Future<Uint8List> deriveWrapKey(List<int> x, int tSeconds) async {
  final hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: KdfService.keyLength);
  final key = await hkdf.deriveKey(
    secretKey: SecretKey(x),
    nonce: u64be(tSeconds),
    info: utf8.encode(QrExportSession.infoString),
  );
  return Uint8List.fromList(await key.extractBytes());
}

/// 条目裁剪映射（features/0005 字段约定）。
Map<String, Object?> cropEntry(AccountEntry e) {
  return {
    'name': e.name,
    'account': e.account,
    'password': e.password,
    'totpSecret': e.totpSecret,
    'totpAlgorithm': e.totpAlgorithm.name,
    'totpDigits': e.totpDigits,
    'totpPeriod': e.totpPeriod,
    'note': e.note,
    'icon': e.icon,
    'color': e.color,
    'favorite': e.favorite,
  };
}

/// 裁剪条目还原为条目值对象：id / categoryId / 时间戳为空壳，
/// 导入时由接收端重新生成（不含归属结构，见 features/0005 非目标）。
AccountEntry uncropEntry(Map<String, Object?> json) {
  return AccountEntry(
    id: '',
    categoryId: '',
    name: (json['name'] ?? '') as String,
    account: (json['account'] ?? '') as String,
    password: (json['password'] ?? '') as String,
    totpSecret: (json['totpSecret'] ?? '') as String,
    totpAlgorithm: TotpAlgorithm.values.firstWhere(
      (a) => a.name == json['totpAlgorithm'],
      orElse: () => TotpAlgorithm.sha1,
    ),
    totpDigits: (json['totpDigits'] ?? 6) as int,
    totpPeriod: (json['totpPeriod'] ?? 30) as int,
    note: (json['note'] ?? '') as String,
    icon: (json['icon'] ?? '') as String,
    color: (json['color'] ?? '') as String,
    favorite: (json['favorite'] ?? false) as bool,
    createdAt: 0,
    updatedAt: 0,
  );
}

/// 二维码导出协议静态入口：分流识别与接收端解码（features/0005）。
class QrExportProtocol {
  QrExportProtocol._();

  /// 扫码文本是否为本协议导出码（features/0005 扫码分流依据；
  /// `otpauth://` 与其余文本不走本分支）。
  static bool isExportUri(String text) {
    return text.startsWith('vlyx://export/v1?d=');
  }

  /// 载荷 URI → 二进制载荷。格式不符抛 [QrExportPayloadException]。
  static Uint8List parsePayload(String uri) {
    if (!uri.startsWith(QrExportSession.uriPrefix)) {
      throw const QrExportPayloadException();
    }
    final encoded = uri.substring(QrExportSession.uriPrefix.length);
    try {
      return b64UrlDecode(encoded);
    } on Object {
      throw const QrExportPayloadException();
    }
  }

  /// 接收端解码：主密码派生 → 解密 → 头字段一致性校验 → 有效期校验
  /// （`T − 30s ≤ now ≤ expiresAt + 30s`）→ 解压还原条目清单。
  ///
  /// 解密先于一切写入，失败即中止，不产生任何条目（features/0005 验收）。
  /// 超出时效抛 [QrExportExpiredException]；主密码错误 / 密文或头部被篡改 /
  /// 格式损坏统一抛 [QrExportPayloadException]（GCM 校验失败不区分细节）。
  static Future<QrExportContent> decode(
    String uri,
    String masterPassword, {
    int? nowMs,
    KdfService kdf = const KdfService(),
  }) async {
    final payload = parsePayload(uri);
    const minLen = QrExportSession.headerLength + 16; // 头 + mac 最短长度
    if (payload.length < minLen || payload[0] != QrExportSession.protocolVersion) {
      throw const QrExportPayloadException();
    }
    var offset = 1;
    final salt = payload.sublist(offset, offset + QrExportSession.saltLength);
    offset += QrExportSession.saltLength;
    final tSeconds = readU64be(payload, offset);
    offset += 8;
    final expiresAt = readU64be(payload, offset);
    offset += 8;
    final nonce = payload.sublist(offset, offset + CipherService.nonceLength);
    offset += CipherService.nonceLength;
    final body = payload.sublist(offset);
    if (body.length < 16) {
      throw const QrExportPayloadException();
    }
    final mac = body.sublist(body.length - 16);
    final cipherText = body.sublist(0, body.length - 16);

    final x = await kdf.deriveKey(masterPassword, salt);
    final wrapKey = await deriveWrapKey(x, tSeconds);
    String plain;
    try {
      final compressed = await CipherService().decrypt(
        EncryptedBox(cipherText: cipherText, nonce: nonce, mac: mac),
        wrapKey,
      );
      plain = utf8.decode(ZLibCodec().decode(compressed));
    } on Object {
      throw const QrExportPayloadException();
    }

    late final Map<String, Object?> json;
    try {
      final decoded = jsonDecode(plain);
      if (decoded is! Map<String, Object?>) {
        throw const FormatException('');
      }
      json = decoded;
    } on Object {
      throw const QrExportPayloadException();
    }
    // 头部 T / expiresAt 无 GCM 覆盖，以明文内副本一致性校验防篡改（ADR 0010）。
    if (json['v'] != QrExportSession.protocolVersion ||
        json['t'] != tSeconds ||
        json['exp'] != expiresAt) {
      throw const QrExportPayloadException();
    }

    final nowSeconds =
        (nowMs ?? DateTime.now().millisecondsSinceEpoch) ~/ 1000;
    final content = QrExportContent(
      generatedAt: tSeconds,
      expiresAt: expiresAt,
      entries: (json['entries'] as List)
          .whereType<Map>()
          .map((e) => uncropEntry(e.cast<String, Object?>()))
          .toList(),
    );
    if (!content.isValidAt(nowSeconds)) {
      throw const QrExportExpiredException();
    }
    return content;
  }
}

/// 解码得到的导出内容（条目清单 + 时效元数据）。
class QrExportContent {
  const QrExportContent({
    required this.generatedAt,
    required this.expiresAt,
    required this.entries,
  });

  /// 生成时刻 T（unix 秒）。
  final int generatedAt;
  final int expiresAt;
  final List<AccountEntry> entries;

  /// 双向时钟容差（秒）：覆盖两端系统时间偏差（ADR 0010）。
  static const int clockToleranceSeconds = 30;

  /// 是否在有效期内：`T − 30s ≤ now ≤ expiresAt + 30s`。
  bool isValidAt(int nowSeconds) {
    return generatedAt - clockToleranceSeconds <= nowSeconds &&
        nowSeconds <= expiresAt + clockToleranceSeconds;
  }
}

/// 二维码导出协议异常基类（文案即 UI 展示文案）。
class QrExportException implements Exception {
  const QrExportException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// 容量超限：单码装不下全部账号，引导改用备份文件导出（features/0002）。
class QrExportCapacityException extends QrExportException {
  const QrExportCapacityException()
      : super('账号数据超出单码容量，请使用备份文件导出');
}

/// 超出时效 / 时钟偏差超容差。
class QrExportExpiredException extends QrExportException {
  const QrExportExpiredException() : super('二维码已过期或设备时间不同步');
}

/// 主密码错误 / 密文被篡改 / 载荷格式损坏（统一文案，不区分细节）。
class QrExportPayloadException extends QrExportException {
  const QrExportPayloadException() : super('主密码错误或二维码已损坏');
}

/// base64url 编码（去 padding；URL 查询值安全字符集）。
String b64UrlEncode(List<int> bytes) {
  return base64Url.encode(bytes).replaceAll('=', '');
}

/// base64url 解码（容忍无 padding 输入）。
Uint8List b64UrlDecode(String input) {
  var padded = input;
  final remainder = padded.length % 4;
  if (remainder == 2) {
    padded += '==';
  } else if (remainder == 3) {
    padded += '=';
  } else if (remainder == 1) {
    throw const FormatException('base64url 长度非法');
  }
  return base64Url.decode(padded);
}

/// 64 位大端序编码（unix 秒时间戳）。
List<int> u64be(int value) {
  return [
    (value >>> 56) & 0xff,
    (value >>> 48) & 0xff,
    (value >>> 40) & 0xff,
    (value >>> 32) & 0xff,
    (value >>> 24) & 0xff,
    (value >>> 16) & 0xff,
    (value >>> 8) & 0xff,
    value & 0xff,
  ];
}

/// 64 位大端序解码。
int readU64be(List<int> bytes, int offset) {
  var value = 0;
  for (var i = 0; i < 8; i++) {
    value = (value << 8) | (bytes[offset + i] & 0xff);
  }
  return value;
}

Uint8List _randomBytes(int length, {Random? random}) {
  final rng = random ?? Random.secure();
  final bytes = Uint8List(length);
  for (var i = 0; i < length; i++) {
    bytes[i] = rng.nextInt(256);
  }
  return bytes;
}

void _zeroFill(Uint8List? bytes) {
  if (bytes != null) {
    bytes.fillRange(0, bytes.length, 0);
  }
}
