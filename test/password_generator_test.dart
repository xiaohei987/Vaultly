import 'package:flutter_test/flutter_test.dart';
import 'package:vaultly/services/password_generator.dart';

/// 密码生成器验收（features/0001）：长度/字符集可调、随机性。
void main() {
  final generator = PasswordGenerator();

  test('长度符合要求', () {
    for (final length in [8, 12, 16, 32, 64]) {
      expect(generator.generate(length: length), hasLength(length));
    }
  });

  test('每个选中的字符集至少出现一次', () {
    final pw = generator.generate(length: 16, symbols: true);
    expect(pw.contains(RegExp(r'[a-z]')), isTrue);
    expect(pw.contains(RegExp(r'[A-Z]')), isTrue);
    expect(pw.contains(RegExp(r'[0-9]')), isTrue);
    expect(pw.contains(RegExp(r'[!@#\$%^&*()\-_=+\[\]{};:,.<>?/~]')), isTrue);
  });

  test('排除字符集后不出现', () {
    final pw = generator.generate(length: 24, symbols: false, upper: false);
    expect(pw.contains(RegExp(r'[A-Z]')), isFalse);
    expect(pw.contains(RegExp(r'[!@#]')), isFalse);
  });

  test('仅一个字符集也可生成', () {
    final pw = generator.generate(length: 10, upper: false, digits: false, symbols: false);
    expect(pw, matches(RegExp(r'^[a-z]{10}$')));
  });

  test('长度小于字符集数量抛参数错误', () {
    expect(
      () => generator.generate(length: 2),
      throwsArgumentError,
    );
  });

  test('多次生成结果不同（随机性抽样）', () {
    final results = {for (var i = 0; i < 20; i++) generator.generate(length: 16)};
    expect(results.length, greaterThan(15), reason: '20 次生成应几乎不重复');
  });
}
