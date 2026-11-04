import 'package:flutter_test/flutter_test.dart';
import 'package:kpasslib/kpasslib.dart';
import 'package:vaultly/models/vault_models.dart';
import 'package:vaultly/services/keepass/kdbx_field_map.dart';

/// 字段映射契约纯函数验收（features/0007 / ADR 0011）：
/// - 条目 id ↔ KDBX UUID 稳定映射（往返不产生重复条目的基础）；
/// - 品牌图标 UUID 确定性派生（重复导出稳定、往返可反查）；
/// - otpauth:// URI 编解码（KeePassXC 惯例）。
void main() {
  group('条目 id ↔ KDBX UUID', () {
    test('UUID v4 形态 id 往返稳定', () {
      const id = '3b241101-e2bb-4255-8caf-4136c566a962';
      final uuid = entryUuidFromVaultlyId(id);
      expect(vaultlyIdFromUuid(uuid), id);
    });

    test('同一 id 多次派生结果一致', () {
      const id = '0f0e0d0c-0b0a-4938-8273-626163737573';
      expect(
        entryUuidFromVaultlyId(id).string,
        entryUuidFromVaultlyId(id).string,
      );
    });

    test('不同 id 派生不同 UUID', () {
      expect(
        entryUuidFromVaultlyId('aaa').string,
        isNot(entryUuidFromVaultlyId('bbb').string),
      );
    });

    test('非 UUID 形态 id 走确定性派生且可反解', () {
      final uuid = entryUuidFromVaultlyId('legacy-1');
      expect(vaultlyIdFromUuid(uuid).length, 36);
    });

    test('零 UUID 反解为全零 hex id', () {
      final zeros = '00000000-0000-0000-0000-000000000000';
      expect(vaultlyIdFromUuid(KdbxUuid.zero), zeros);
    });
  });

  group('品牌图标 UUID', () {
    test('同一品牌派生稳定，跨品牌不同', () {
      expect(brandIconUuid('github').string, brandIconUuid('github').string);
      expect(
        brandIconUuid('github').string,
        isNot(brandIconUuid('gitlab').string),
      );
    });
  });

  group('otpauth URI', () {
    test('编码含 secret / algorithm / digits / period', () {
      final entry = AccountEntry(
        id: 'e1',
        categoryId: 'c1',
        name: '示例站',
        account: 'user@example.com',
        totpSecret: 'JBSWY3DPEHPK3PXP',
        totpAlgorithm: TotpAlgorithm.sha256,
        totpDigits: 8,
        totpPeriod: 60,
        createdAt: 0,
        updatedAt: 0,
      );
      final uri = encodeOtpUri(entry);
      expect(uri, startsWith('otpauth://totp/'));
      expect(uri, contains('secret=JBSWY3DPEHPK3PXP'));
      expect(uri, contains('algorithm=SHA256'));
      expect(uri, contains('digits=8'));
      expect(uri, contains('period=60'));
    });

    test('解码往返：参数逐项一致', () {
      const uri = 'otpauth://totp/Vaultly:user%40x.com'
          '?secret=JBSWY3DPEHPK3PXP&algorithm=SHA512&digits=8&period=60';
      final config = decodeOtpUri(uri)!;
      expect(config.secret, 'JBSWY3DPEHPK3PXP');
      expect(config.algorithm, TotpAlgorithm.sha512);
      expect(config.digits, 8);
      expect(config.period, 60);
    });

    test('缺省参数回退 SHA1 / 6 位 / 30 秒', () {
      final config =
          decodeOtpUri('otpauth://totp/x?secret=ABC')!;
      expect(config.algorithm, TotpAlgorithm.sha1);
      expect(config.digits, 6);
      expect(config.period, 30);
    });

    test('非法 URI 返回 null（导入容错）', () {
      expect(decodeOtpUri('https://example.com'), isNull);
      expect(decodeOtpUri('otpauth://totp/x?digits=8'), isNull);
      expect(decodeOtpUri('not a uri'), isNull);
    });
  });
}
