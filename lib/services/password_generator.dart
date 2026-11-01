import 'dart:math';

/// 随机强密码生成器（features/0001：长度 / 字符集可调）。
class PasswordGenerator {
  static const String lowerChars = 'abcdefghijklmnopqrstuvwxyz';
  static const String upperChars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ';
  static const String digitChars = '0123456789';
  static const String symbolChars = r'!@#$%^&*()-_=+[]{};:,.<>?/~';

  final Random _random;

  PasswordGenerator({Random? random}) : _random = random ?? Random.secure();

  /// 生成随机密码：保证每个选中的字符集至少出现一次，其余随机填充后打乱。
  String generate({
    int length = 16,
    bool lower = true,
    bool upper = true,
    bool digits = true,
    bool symbols = true,
  }) {
    final pools = <String>[
      if (lower) lowerChars,
      if (upper) upperChars,
      if (digits) digitChars,
      if (symbols) symbolChars,
    ];
    if (pools.isEmpty) {
      throw ArgumentError('至少需要选择一个字符集');
    }
    if (length < pools.length) {
      throw ArgumentError('长度需不少于所选字符集数量');
    }
    final all = pools.join();
    final chars = List<int>.generate(
      length,
      (_) => all.codeUnitAt(_random.nextInt(all.length)),
    );
    // 保证每个选中集合至少一个字符。
    for (var i = 0; i < pools.length; i++) {
      chars[i] = pools[i].codeUnitAt(_random.nextInt(pools[i].length));
    }
    // Fisher-Yates 洗牌。
    for (var i = chars.length - 1; i > 0; i--) {
      final j = _random.nextInt(i + 1);
      final tmp = chars[i];
      chars[i] = chars[j];
      chars[j] = tmp;
    }
    return String.fromCharCodes(chars);
  }
}
