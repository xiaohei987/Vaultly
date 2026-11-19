import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:vaultly/services/platform/platform_channels.dart';

/// Windows 实机平台通道验收（features/0008〔实机〕DPAPI 项）：
/// 以真实 runner 进程 + 原生 CryptProtectData 实现验证 RK 机密存储的
/// 写入 / 读取 / 删除往返。
///
/// 不触碰库数据：仅使用独立探针键（`it_dpapi_probe`），结束后删除清理；
/// 不调用 authenticate（需真实用户手势完成 Windows Hello 交互）。
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('RK 经 DPAPI：写入 / 读取往返一致，删除后不可读，落盘为 VLYS 密文', (
    tester,
  ) async {
    final gateway = PlatformGateway();
    const probeKey = 'it_dpapi_probe';

    // 应用数据目录可达（桌面须显式创建）。
    final appDir = await gateway.getAppDataDir();
    expect(appDir, isNotEmpty);
    expect(Directory(appDir).existsSync(), isTrue);

    // 写入 → 读取往返一致（含非 ASCII 内容，覆盖 Base64 编解码）。
    final payload = utf8.encode('dpapi-probe-数据-0123456789abcdef');
    await gateway.secureWrite(probeKey, payload);
    final roundtrip = await gateway.secureRead(probeKey);
    expect(roundtrip, isNotNull);
    expect(utf8.decode(roundtrip!), utf8.decode(payload));

    // 落盘形态：secure/<键名>.bin，VLYS 魔数 + 1 字节版本 + DPAPI 密文
    // （密文长度随 DPAPI 上下文变化，仅校验头部与长度下限）。
    final probeFile = File(
      '$appDir/secure/$probeKey.bin',
    );
    expect(probeFile.existsSync(), isTrue, reason: probeFile.path);
    final bytes = probeFile.readAsBytesSync();
    expect(bytes.length, greaterThan(4 + 1 + 16));
    expect(utf8.decode(bytes.sublist(0, 4)), 'VLYS');

    // 删除 → 不可读（删除后 biometric 包装不可用的存储侧语义）。
    await gateway.secureDelete(probeKey);
    final afterDelete = await gateway.secureRead(probeKey);
    expect(afterDelete, isNull);
    expect(probeFile.existsSync(), isFalse);

    // 重复删除幂等（文件已不存在不报错）。
    await gateway.secureDelete(probeKey);
  });

  testWidgets('isBiometricAvailable 通道可达（诊断输出，不硬断言本机 Hello 状态）', (
    tester,
  ) async {
    final gateway = PlatformGateway();
    final available = await gateway.isBiometricAvailable();
    // ignore: avoid_print
    print('IT-DPAPI isBiometricAvailable=$available');
    expect(available, isA<bool>());
  });
}
