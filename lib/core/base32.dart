import 'dart:typed_data';

/// Base32 编解码（RFC 4648 字母表），用于 TOTP 密钥录入。
///
/// 仅实现解码所需的宽松解析：忽略空格 / 连字符 / 大小写、容忍填充 `=`，
/// 录入场景用户常从验证器应用粘贴带格式分隔的密钥。
class Base32 {
  static const String alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';

  /// 解码 Base32 字符串；非法字符抛 [FormatException]。
  static Uint8List decode(String input) {
    final cleaned = _clean(input);
    if (cleaned.isEmpty) {
      throw const FormatException('Base32 输入为空');
    }
    var bits = 0;
    var value = 0;
    final out = BytesBuilder();
    for (final char in cleaned.split('')) {
      final idx = alphabet.indexOf(char);
      if (idx < 0) {
        throw FormatException('非法 Base32 字符: $char');
      }
      value = (value << 5) | idx;
      bits += 5;
      if (bits >= 8) {
        out.addByte((value >> (bits - 8)) & 0xff);
        bits -= 8;
      }
    }
    return out.toBytes();
  }

  /// 编码（RFC 4648：输出长度补齐到 8 的倍数，`=` 填充），
  /// 用于展示 / 测试。
  static String encode(List<int> bytes) {
    var bits = 0;
    var value = 0;
    final out = StringBuffer();
    for (final byte in bytes) {
      value = (value << 8) | (byte & 0xff);
      bits += 8;
      while (bits >= 5) {
        out.write(alphabet[(value >> (bits - 5)) & 31]);
        bits -= 5;
      }
    }
    if (bits > 0) {
      out.write(alphabet[(value << (5 - bits)) & 31]);
    }
    while (out.length % 8 != 0) {
      out.write('=');
    }
    return out.toString();
  }

  /// 判断输入是否“看起来像” Base32 密钥（清洗后全部为合法字母表字符）。
  static bool looksLikeBase32(String input) {
    final cleaned = _clean(input);
    if (cleaned.length < 8) {
      return false;
    }
    for (final char in cleaned.split('')) {
      if (!alphabet.contains(char)) {
        return false;
      }
    }
    return true;
  }

  static String _clean(String input) {
    final buffer = StringBuffer();
    for (final code in input.runes) {
      final char = String.fromCharCode(code);
      if (char == ' ' || char == '-' || char == '=') {
        continue;
      }
      buffer.write(char.toUpperCase());
    }
    return buffer.toString();
  }
}
