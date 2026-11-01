import 'package:flutter_test/flutter_test.dart';
import 'package:vaultly/services/weak_password.dart';

/// 弱密码检测验收（features/0001）：纯本地规则标记弱密码与重复使用。
void main() {
  const detector = WeakPasswordDetector();

  test('短密码判弱', () {
    final r = detector.evaluate('ab1');
    expect(r.isWeak, isTrue);
    expect(r.reasons, contains('长度不足 8 位'));
  });

  test('字符种类单一判弱', () {
    expect(detector.evaluate('abcdefgh').isWeak, isTrue);
    expect(detector.evaluate('1234567890').isWeak, isTrue);
    expect(detector.evaluate('Abcdefg1').isWeak, isFalse);
  });

  test('常见弱口令判弱', () {
    final r = detector.evaluate('password');
    expect(r.isWeak, isTrue);
    expect(r.reasons, contains('常见弱口令'));
  });

  test('强密码不判弱', () {
    expect(detector.evaluate('qW3#tY8!mK2\$pL9@').isWeak, isFalse);
  });

  test('空密码不标记（未设置密码的条目）', () {
    expect(detector.evaluate('').isWeak, isFalse);
  });

  test('重复使用：同密码条目数 > 1 即复用', () {
    expect(detector.isReused(1), isFalse);
    expect(detector.isReused(2), isTrue);
    expect(detector.isReused(5), isTrue);
  });
}
