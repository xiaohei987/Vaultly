/// 弱密码检测（features/0001 辅助能力）。
///
/// 纯本地规则：长度、字符复杂度、常见弱口令表；「重复使用」由调用方
/// 用同口令的其他条目集合传入。不联网查询泄露库，符合本地优先原则。
/// 标记不入库，对条目密码实时计算。
class WeakPasswordDetector {
  const WeakPasswordDetector();

  /// 常见弱口令表（截取 top 常见条目，仅作本地规则用途）。
  static const Set<String> commonPasswords = {
    '123456', 'password', '123456789', '12345678', '12345', 'qwerty',
    'abc123', '111111', '123123', 'admin', 'letmein', 'welcome',
    'monkey', 'dragon', 'football', 'iloveyou', 'admin123', 'password1',
    'qwerty123', '000000', '123qwe', '1q2w3e4r', 'aa123456', '654321',
    '666666', '555555', '888888', 'google', 'facebook', 'instagram',
    'qq123456', 'woaini', 'zxcvbnm', 'asdfghjkl', 'qazwsx', 'test123',
    'root', 'toor', 'pass123', 'a123456', '1234qwer', 'sunshine',
    'master', 'hello', 'freedom', 'whatever', 'trustno1', 'changeme',
  };

  /// 检测单个密码强度。返回 reasons 为空即非弱密码。
  WeakPasswordResult evaluate(String password) {
    final reasons = <String>[];
    if (password.isEmpty) {
      return const WeakPasswordResult(isWeak: false, reasons: []);
    }
    if (password.length < 8) {
      reasons.add('长度不足 8 位');
    }
    var hasLower = false;
    var hasUpper = false;
    var hasDigit = false;
    var hasSymbol = false;
    for (final rune in password.runes) {
      if (rune >= 0x30 && rune <= 0x39) {
        hasDigit = true;
      } else if (rune >= 0x41 && rune <= 0x5a) {
        hasUpper = true;
      } else if (rune >= 0x61 && rune <= 0x7a) {
        hasLower = true;
      } else {
        hasSymbol = true;
      }
    }
    final variety = [hasLower, hasUpper, hasDigit, hasSymbol]
        .where((v) => v)
        .length;
    if (variety <= 1 && password.length < 20) {
      reasons.add('字符种类单一');
    }
    if (commonPasswords.contains(password.toLowerCase())) {
      reasons.add('常见弱口令');
    }
    return WeakPasswordResult(isWeak: reasons.isNotEmpty, reasons: reasons);
  }

  /// 重复使用检测：[samePasswordCount] 为使用同一密码的非删除条目总数
  ///（含当前条目）。大于 1 即存在复用。
  bool isReused(int samePasswordCount) => samePasswordCount > 1;
}

class WeakPasswordResult {
  const WeakPasswordResult({required this.isWeak, required this.reasons});

  final bool isWeak;
  final List<String> reasons;
}
