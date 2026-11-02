import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:vaultly/models/vault_models.dart';
import 'package:vaultly/services/crypto/kdf.dart';
import 'package:vaultly/services/crypto/key_wrapper.dart';
import 'package:vaultly/services/platform/platform_channels.dart';
import 'package:vaultly/services/settings_service.dart';
import 'package:vaultly/services/vault_session.dart';

/// 会话编排验收（features/0001 安全能力 + ADR 0004/0005）：
/// 创建库 / 主密码解锁（错误密码拒绝）/ 主密码校验 / 生物识别开关与解锁 /
/// 换主密码 / 锁定清密钥。
void main() {
  late Directory tmp;
  late FakePlatformGateway platform;
  late VaultSession session;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('vaultly_session_test');
    platform = FakePlatformGateway(appDir: tmp.path);
    final settings = SettingsService(
      file: File('${tmp.path}${Platform.pathSeparator}settings.json'),
    );
    await settings.load();
    session = VaultSession(
      appDir: tmp.path,
      platform: platform,
      settings: settings,
      keyWrapper: KeyWrapper(
        // 测试用小参数（生产 m=64MiB/t=3/p=1）。
        kdf: const KdfService(memoryKiB: 1024, iterations: 1, parallelism: 1),
      ),
    );
  });

  tearDown(() {
    tmp.deleteSync(recursive: true);
  });

  test('创建库 → 锁定 → 主密码解锁；错误密码拒绝', () async {
    expect(session.hasVault, isFalse);
    await session.createVault('master-pw-1');
    expect(session.hasVault, isTrue);
    expect(session.isUnlocked, isTrue);
    expect(session.repository!.dek, hasLength(32), reason: 'DEK 仅内存持有');

    session.lock();
    expect(session.isUnlocked, isFalse);

    await expectLater(
      session.unlockWithPassword('wrong-pw'),
      throwsA(isA<KeyWrapException>()),
    );
    expect(session.isUnlocked, isFalse);

    await session.unlockWithPassword('master-pw-1');
    expect(session.isUnlocked, isTrue);
  });

  test('verifyMasterPassword 仅校验、不改变解锁状态（导出确认用）', () async {
    await session.createVault('master-pw-1');
    session.lock();
    expect(await session.verifyMasterPassword('master-pw-1'), isTrue);
    expect(await session.verifyMasterPassword('nope'), isFalse);
    expect(session.isUnlocked, isFalse, reason: '校验不应解锁');
  });

  test('生物识别开关与解锁；认证拒绝或关闭后回落主密码', () async {
    await session.createVault('master-pw-1');
    platform.authenticated = true;
    await session.enableBiometrics();
    expect(session.meta!.biometricEnabled, isTrue);
    expect(platform.secureStore.containsKey('vaultly.rk'), isTrue);

    session.lock();
    await session.unlockWithBiometrics();
    expect(session.isUnlocked, isTrue);

    // 认证拒绝时解锁失败。
    session.lock();
    platform.authenticated = false;
    await expectLater(
      session.unlockWithBiometrics(),
      throwsA(isA<KeyWrapException>()),
    );

    // 关闭后 RK 与包装记录被移除，只能用主密码。
    await session.unlockWithPassword('master-pw-1');
    await session.disableBiometrics();
    expect(session.meta!.biometricEnabled, isFalse);
    expect(platform.secureStore.containsKey('vaultly.rk'), isFalse);
    platform.authenticated = true;
    session.lock();
    await expectLater(
      session.unlockWithBiometrics(),
      throwsA(isA<KeyWrapException>()),
    );
    await session.unlockWithPassword('master-pw-1');
    expect(session.isUnlocked, isTrue);
  });

  test('换主密码：新密码可解锁、旧密码失效、库数据不变', () async {
    await session.createVault('master-pw-1');
    await session.changeMasterPassword('new-master-pw');

    session.lock();
    await expectLater(
      session.unlockWithPassword('master-pw-1'),
      throwsA(isA<KeyWrapException>()),
    );
    await session.unlockWithPassword('new-master-pw');
    expect(session.isUnlocked, isTrue);
    // 库文件未被改动：预置分类仍完整可读。
    expect(
      session.repository!.snapshot.categories.map((c) => c.name),
      containsAll(BuiltInCategories.names),
    );
  });

  test('主密码强度校验（ADR 0006：UI 约束）', () {
    expect(VaultSession.validateMasterPassword('short1!'), isNotNull);
    expect(VaultSession.validateMasterPassword('long-enough-password'), isNull);
  });
}

/// 平台通道假实现：内存安全存储 + 可配置的认证结果（不依赖真实平台）。
class FakePlatformGateway extends PlatformGateway {
  FakePlatformGateway({required this.appDir});

  final String appDir;
  bool authenticated = true;
  final Map<String, List<int>> secureStore = {};

  @override
  Future<String> getAppDataDir() async => appDir;

  @override
  Future<void> secureWrite(String key, List<int> bytes) async {
    secureStore[key] = List<int>.of(bytes);
  }

  @override
  Future<Uint8List?> secureRead(String key) async {
    final value = secureStore[key];
    return value == null ? null : Uint8List.fromList(value);
  }

  @override
  Future<void> secureDelete(String key) async {
    secureStore.remove(key);
  }

  @override
  Future<bool> authenticate({required String reason}) async => authenticated;

  @override
  Future<bool> isBiometricAvailable() async => true;
}
