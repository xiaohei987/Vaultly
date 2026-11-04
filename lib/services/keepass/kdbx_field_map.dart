/// Vaultly ↔ KDBX 字段映射契约（ADR 0011「字段映射契约」的实现常量与纯函数）。
///
/// 本模块无状态、无 Flutter 依赖，可脱离引擎单测。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:kpasslib/kpasslib.dart';

import '../../models/vault_models.dart';

/// 条目标准字段键（KeePass 惯例）。
abstract final class KdbxFieldKeys {
  static const String title = 'Title';
  static const String userName = 'UserName';
  static const String password = 'Password';
  static const String notes = 'Notes';

  /// TOTP 配置自定义字段键（KeePassXC / KeePassium / Strongbox 惯例）。
  static const String otp = 'otp';
}

/// favorite 变通映射的保留标签名（KDBX 无原生收藏位，ADR 0011）。
const String favoriteTagName = '收藏';

/// 由 Vaultly 条目 id 推导稳定的 KDBX 条目 UUID（往返不产生重复条目）。
///
/// Vaultly 条目 id 为 UUID v4 十六进制串（含连字符）：去掉连字符按 16 字节
/// 直接映射；非 UUID 形态（理论不可达，防御旧数据）以 SHA-256 派生。
KdbxUuid entryUuidFromVaultlyId(String id) {
  final hex = id.replaceAll('-', '').toLowerCase();
  if (hex.length == 32 && RegExp(r'^[0-9a-f]+$').hasMatch(hex)) {
    final bytes = <int>[
      for (var i = 0; i < 16; i++)
        int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16),
    ];
    return KdbxUuid.fromBytes(bytes);
  }
  return KdbxUuid.fromBytes(
    deriveUuidBytes('vaultly-entry:$id'),
  );
}

/// KDBX 条目 UUID → Vaultly 条目 id（hex 串 + 连字符格式）。
String vaultlyIdFromUuid(KdbxUuid uuid) {
  final hex = uuid.bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
      '${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
}

/// 由品牌 slug 确定性派生 KDBX 自定义图标 UUID（重复导出稳定、往返可反查）。
KdbxUuid brandIconUuid(String slug) {
  return KdbxUuid.fromBytes(deriveUuidBytes('vaultly-brand-icon:$slug'));
}

/// 确定性 16 字节派生：SHA-256(领域前缀 + 原文) 取前 16 字节。
Uint8List deriveUuidBytes(String source) {
  final digest = sha256.convert(utf8.encode(source)).bytes;
  return Uint8List.fromList(digest.sublist(0, 16));
}

/// 编码 Vaultly TOTP 配置为 `otpauth://` URI（KeePassXC 惯例，ADR 0011）。
String encodeOtpUri(AccountEntry entry) {
  final label = entry.account.isNotEmpty
      ? '${entry.name}:${Uri.encodeComponent(entry.account)}'
      : Uri.encodeComponent(entry.name);
  final query = <String>[
    'secret=${Uri.encodeComponent(entry.totpSecret)}',
    'algorithm=${entry.totpAlgorithm.name.toUpperCase()}',
    'digits=${entry.totpDigits}',
    'period=${entry.totpPeriod}',
  ].join('&');
  return 'otpauth://totp/$label?$query';
}

/// 解析 `otpauth://` URI → TOTP 配置。非法输入返回 null（导入容错）。
OtpConfig? decodeOtpUri(String uri) {
  final parsed = Uri.tryParse(uri);
  if (parsed == null ||
      parsed.scheme != 'otpauth' ||
      (parsed.host != 'totp' && parsed.host != 'hotp')) {
    return null;
  }
  final params = <String, String>{};
  parsed.queryParameters.forEach((k, v) => params[k.toLowerCase()] = v);
  final secret = params['secret'];
  if (secret == null || secret.isEmpty) {
    return null;
  }
  TotpAlgorithm algorithm = TotpAlgorithm.sha1;
  final algoName = params['algorithm']?.toUpperCase();
  for (final a in TotpAlgorithm.values) {
    if (a.name.toUpperCase() == algoName) {
      algorithm = a;
    }
  }
  final digits = int.tryParse(params['digits'] ?? '') ?? 6;
  final period = int.tryParse(params['period'] ?? '') ?? 30;
  return OtpConfig(
    secret: secret,
    algorithm: algorithm,
    digits: digits.clamp(6, 10),
    period: period.clamp(15, 120),
  );
}

/// 解析后的 TOTP 配置值对象。
class OtpConfig {
  const OtpConfig({
    required this.secret,
    required this.algorithm,
    required this.digits,
    required this.period,
  });

  final String secret;
  final TotpAlgorithm algorithm;
  final int digits;
  final int period;
}
