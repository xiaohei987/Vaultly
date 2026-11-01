import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;

import '../core/base32.dart';
import '../models/vault_models.dart';

export '../models/vault_models.dart' show TotpAlgorithm;

/// TOTP 动态验证码（RFC 6238），按 interfaces/0001 的约定自实现：
/// 默认 6 位 / 30 秒 / SHA1，支持 SHA256 / SHA512 与 8 位。
///
/// 测试验收使用 RFC 6238 附录 B 测试向量（见 test/totp_test.dart）。
class TotpService {
  /// 计算时刻 [time]（Epoch 毫秒）的动态验证码。
  static String generateCode({
    required String secretBase32,
    required int digits,
    required int period,
    required TotpAlgorithm algorithm,
    int? timeMs,
  }) {
    final secret = Base32.decode(secretBase32);
    return generateCodeFromSecret(
      secret: secret,
      digits: digits,
      period: period,
      algorithm: algorithm,
      timeMs: timeMs,
    );
  }

  /// 供已解码密钥直接计算的入口。
  static String generateCodeFromSecret({
    required List<int> secret,
    required int digits,
    required int period,
    required TotpAlgorithm algorithm,
    int? timeMs,
  }) {
    final time = timeMs ?? DateTime.now().millisecondsSinceEpoch;
    final counter = (time ~/ 1000) ~/ period;
    return generateCodeFromCounter(
      secret: secret,
      counter: counter,
      digits: digits,
      algorithm: algorithm,
    );
  }

  /// 基于 HMAC 计数器的核心实现（RFC 4226 动态截断）。
  static String generateCodeFromCounter({
    required List<int> secret,
    required int counter,
    required int digits,
    required TotpAlgorithm algorithm,
  }) {
    if (secret.isEmpty) {
      throw const FormatException('TOTP 密钥为空');
    }
    if (digits != 6 && digits != 8) {
      throw FormatException('不支持的验证码位数: $digits');
    }
    // 计数器按 64 位大端序展开（dart:int 为 64 位有符号，无符号移位处理高位）。
    final high = (counter >>> 32) & 0xffffffff;
    final low = counter & 0xffffffff;
    final message = [
      (high >> 24) & 0xff,
      (high >> 16) & 0xff,
      (high >> 8) & 0xff,
      high & 0xff,
      (low >> 24) & 0xff,
      (low >> 16) & 0xff,
      (low >> 8) & 0xff,
      low & 0xff,
    ];
    final mac = _hmac(algorithm, secret, message).bytes;
    final offset = mac[mac.length - 1] & 0x0f;
    final binary =
        ((mac[offset] & 0x7f) << 24) |
        ((mac[offset + 1] & 0xff) << 16) |
        ((mac[offset + 2] & 0xff) << 8) |
        (mac[offset + 3] & 0xff);
    final code = binary % _pow10(digits);
    return code.toString().padLeft(digits, '0');
  }

  /// 当前验证码剩余有效毫秒数，用于进度展示。
  static int remainingMs({required int period, int? timeMs}) {
    final time = timeMs ?? DateTime.now().millisecondsSinceEpoch;
    final periodMs = period * 1000;
    return periodMs - (time % periodMs);
  }

  /// 解析用户粘贴的 TOTP 配置：支持裸 Base32 密钥与 otpauth:// URI。
  /// 返回解析结果；无法识别时抛 [FormatException]。
  static ParsedTotpSecret parsePastedSecret(String input) {
    final trimmed = input.trim();
    if (trimmed.startsWith('otpauth://totp/')) {
      return _parseOtpauthUri(trimmed);
    }
    if (Base32.looksLikeBase32(trimmed)) {
      return ParsedTotpSecret(
        secretBase32: _normalizeBase32(trimmed),
        algorithm: TotpAlgorithm.sha1,
        digits: 6,
        period: 30,
      );
    }
    throw const FormatException('无法识别的 TOTP 密钥（支持 Base32 或 otpauth:// 链接）');
  }

  static ParsedTotpSecret _parseOtpauthUri(String uri) {
    final parsed = Uri.tryParse(uri);
    if (parsed == null || parsed.scheme != 'otpauth') {
      throw const FormatException('无效的 otpauth:// 链接');
    }
    final params = parsed.queryParameters;
    final secret = params['secret'];
    if (secret == null || !Base32.looksLikeBase32(secret)) {
      throw const FormatException('otpauth 链接缺少有效 secret');
    }
    final digits = int.tryParse(params['digits'] ?? '') ?? 6;
    final period = int.tryParse(params['period'] ?? '') ?? 30;
    // otpauth 参数为 SHA1/SHA256/SHA512 大写；枚举名为小写，比较需归一。
    final algorithm = TotpAlgorithm.values.firstWhere(
      (a) => a.name.toUpperCase() == (params['algorithm'] ?? 'SHA1').toUpperCase(),
      orElse: () => TotpAlgorithm.sha1,
    );
    return ParsedTotpSecret(
      secretBase32: _normalizeBase32(secret),
      algorithm: algorithm,
      digits: digits == 8 ? 8 : 6,
      period: period <= 0 ? 30 : period,
    );
  }

  static String _normalizeBase32(String input) {
    final buffer = StringBuffer();
    for (final code in input.toUpperCase().runes) {
      final char = String.fromCharCode(code);
      if (char == ' ' || char == '-' || char == '=') {
        continue;
      }
      buffer.write(char);
    }
    return buffer.toString();
  }

  static crypto.Digest _hmac(
    TotpAlgorithm algorithm,
    List<int> key,
    List<int> message,
  ) {
    final keyBytes = Uint8List.fromList(key);
    final msgBytes = Uint8List.fromList(message);
    switch (algorithm) {
      case TotpAlgorithm.sha1:
        return crypto.Hmac(crypto.sha1, keyBytes).convert(msgBytes);
      case TotpAlgorithm.sha256:
        return crypto.Hmac(crypto.sha256, keyBytes).convert(msgBytes);
      case TotpAlgorithm.sha512:
        return crypto.Hmac(crypto.sha512, keyBytes).convert(msgBytes);
    }
  }

  static int _pow10(int digits) {
    var result = 1;
    for (var i = 0; i < digits; i++) {
      result *= 10;
    }
    return result;
  }
}

/// 粘贴输入的 TOTP 解析结果（features/0001：裸 Base32 或 otpauth:// 链接）。
class ParsedTotpSecret {
  const ParsedTotpSecret({
    required this.secretBase32,
    required this.algorithm,
    required this.digits,
    required this.period,
  });

  final String secretBase32;
  final TotpAlgorithm algorithm;
  final int digits;
  final int period;
}

