import 'dart:math';

/// 生成 UUID v4（随机版本），用于条目 / 分类 / 标签 / 历史记录主键。
///
/// 不引入 uuid 包：v4 只需密码学随机数 + 版本位拼装，
/// Random.secure 由 dart:math 提供（底层接入系统 CSPRNG）。
String uuidV4() {
  final random = Random.secure();
  final bytes = List<int>.generate(16, (_) => random.nextInt(256));
  // version 4
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  // variant 10xx
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
      '${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
}
