import 'package:flutter_test/flutter_test.dart';
import 'package:vaultly/core/base32.dart';
import 'package:vaultly/core/ids.dart';

/// 冒烟测试：核心工具与模型构建可独立运行（不依赖平台通道）。
void main() {
  test('uuidV4 唯一性与格式', () {
    final ids = {for (var i = 0; i < 100; i++) uuidV4()};
    expect(ids, hasLength(100));
    final pattern = RegExp(
      r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
    );
    for (final id in ids) {
      expect(pattern.hasMatch(id), isTrue, reason: id);
    }
  });

  test('Base32 解码 Google Authenticator 样例密钥', () {
    final decoded = Base32.decode('JBSWY3DPEHPK3PXP');
    expect(decoded, isNotEmpty);
    expect(Base32.encode(decoded), 'JBSWY3DPEHPK3PXP');
  });
}
