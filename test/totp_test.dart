import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:vaultly/core/base32.dart';
import 'package:vaultly/services/totp.dart';

/// TOTP 验收：RFC 6238 附录 B 测试向量（8 位）+ Base32 + 粘贴解析。
/// 契约：docs/spec/interfaces/0001「TOTP 计算…用 RFC 6238 附录 B 测试向量
/// 做单元测试验收」。
void main() {
  group('RFC 6238 附录 B 测试向量（T0=0, X=30, 8 位）', () {
    // 三种 HMAC 算法的 ASCII 种子（20 / 32 / 64 字节）。
    final sha1Seed = utf8.encode('12345678901234567890');
    final sha256Seed = utf8.encode('12345678901234567890123456789012');
    final sha512Seed =
        utf8.encode('1234567890123456789012345678901234567890123456789012345678901234');

    // (T, SHA1, SHA256, SHA512)
    const cases = [
      [59, '94287082', '46119246', '90693936'],
      [1111111109, '07081804', '68084774', '25091201'],
      [1111111111, '14050471', '67062674', '99943326'],
      [1234567890, '89005924', '91819424', '93441116'],
      [2000000000, '69279037', '90698825', '38618901'],
      [20000000000, '65353130', '77737706', '47863826'],
    ];

    test('SHA1', () {
      for (final c in cases) {
        final code = TotpService.generateCodeFromSecret(
          secret: sha1Seed,
          counter: (c[0] as int) ~/ 30,
          digits: 8,
          algorithm: TotpAlgorithm.sha1,
        );
        expect(code, c[1], reason: 'T=${c[0]}');
      }
    });

    test('SHA256', () {
      for (final c in cases) {
        final code = TotpService.generateCodeFromSecret(
          secret: sha256Seed,
          counter: (c[0] as int) ~/ 30,
          digits: 8,
          algorithm: TotpAlgorithm.sha256,
        );
        expect(code, c[2], reason: 'T=${c[0]}');
      }
    });

    test('SHA512', () {
      for (final c in cases) {
        final code = TotpService.generateCodeFromSecret(
          secret: sha512Seed,
          counter: (c[0] as int) ~/ 30,
          digits: 8,
          algorithm: TotpAlgorithm.sha512,
        );
        expect(code, c[3], reason: 'T=${c[0]}');
      }
    });

    test('6 位与毫秒时间入口与 RFC 向量自洽', () {
      // 与 8 位向量同一 HMAC/截断路径，仅取模位数不同。
      final code = TotpService.generateCode(
        secretBase32: Base32.encode(sha1Seed),
        digits: 8,
        period: 30,
        algorithm: TotpAlgorithm.sha1,
        timeMs: 59 * 1000,
      );
      expect(code, '94287082');
      final code6 = TotpService.generateCode(
        secretBase32: Base32.encode(sha1Seed),
        digits: 6,
        period: 30,
        algorithm: TotpAlgorithm.sha1,
        timeMs: 59 * 1000,
      );
      expect(code6, code.substring(code.length - 6));
    });
  });

  group('Base32（RFC 4648）', () {
    test('标准向量', () {
      expect(Base32.encode(utf8.encode('foo')), 'MZXW6===');
      expect(Base32.encode(utf8.encode('foob')), 'MZXW6YQ=');
      expect(Base32.encode(utf8.encode('fooba')), 'MZXW6YTB');
      expect(Base32.encode(utf8.encode('foobar')), 'MZXW6YTBOI');
      expect(utf8.decode(Base32.decode('MZXW6===')), 'foo');
      expect(utf8.decode(Base32.decode('MZXW6YTBOI')), 'foobar');
    });

    test('容错：空格/连字符/小写/填充', () {
      expect(
        utf8.decode(Base32.decode('mzxw6 ytb-oi=')),
        'foobar',
      );
    });

    test('Google Authenticator 常见密钥往返', () {
      const secret = 'JBSWY3DPEHPK3PXP';
      expect(Base32.looksLikeBase32(secret), isTrue);
      expect(Base32.encode(Base32.decode(secret)), secret);
    });

    test('非法字符抛 FormatException', () {
      expect(() => Base32.decode('ABC1'), throwsFormatException);
    });
  });

  group('粘贴解析', () {
    test('otpauth:// URI', () {
      final parsed = TotpService.parsePastedSecret(
        'otpauth://totp/GitHub:me@example.com?secret=JBSWY3DPEHPK3PXP'
        '&issuer=GitHub&algorithm=SHA1&digits=6&period=30',
      );
      expect(parsed.secretBase32, 'JBSWY3DPEHPK3PXP');
      expect(parsed.algorithm, TotpAlgorithm.sha1);
      expect(parsed.digits, 6);
      expect(parsed.period, 30);
    });

    test('otpauth SHA256/8位/自定义周期', () {
      final parsed = TotpService.parsePastedSecret(
        'otpauth://totp/x?secret=JBSWY3DPEHPK3PXP&algorithm=SHA256&digits=8&period=60',
      );
      expect(parsed.algorithm, TotpAlgorithm.sha256);
      expect(parsed.digits, 8);
      expect(parsed.period, 60);
    });

    test('裸 Base32（含空格）', () {
      final parsed = TotpService.parsePastedSecret('jbsw y3dp ehpk 3pxp');
      expect(parsed.secretBase32, 'JBSWY3DPEHPK3PXP');
    });

    test('非法输入抛异常', () {
      expect(() => TotpService.parsePastedSecret('hello world 123!'),
          throwsFormatException);
    });
  });

  test('剩余毫秒计算', () {
    // T=59s, period=30 → 59 % 30 = 29 → 剩余 1000ms。
    expect(
      TotpService.remainingMs(period: 30, timeMs: 59 * 1000),
      1000,
    );
  });
}
