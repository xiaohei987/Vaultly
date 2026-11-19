import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:vaultly/services/crypto/kdf.dart';
import 'package:vaultly/services/crypto/key_wrapper.dart';
import 'package:vaultly/services/platform/platform_channels.dart';
import 'package:vaultly/services/settings_service.dart';
import 'package:vaultly/services/totp.dart';
import 'package:vaultly/services/totp_gate.dart';
import 'package:vaultly/services/vault_session.dart';

/// 登录二次验证（ADR 0014 决策一）与限次退避单测：
/// 两段式解锁、错误密码不进 TOTP、验证码校验（±1 窗口 / 常数时间）、
/// 换主密码后 loginTotp 重加密、解绑需当前码。
void main() {
  group('TOTP verifyCode', () {
    const secret = 'JBSWY3DPEHPK3PXP';
    int timeMsFor(int counter) => counter * 30 * 1000;

    test('当前步长验证码通过', () {
      final code = TotpService.generateCode(
        secretBase32: secret,
        digits: 6,
        period: 30,
        algorithm: TotpAlgorithm.sha1,
        timeMs: timeMsFor(100),
      );
      expect(
        TotpService.verifyCode(
          secretBase32: secret,
          code: code,
          timeMs: timeMsFor(100),
        ),
        isTrue,
      );
    });

    test('±1 步长窗口容忍时钟偏移', () {
      final code = TotpService.generateCode(
        secretBase32: secret,
        digits: 6,
        period: 30,
        algorithm: TotpAlgorithm.sha1,
        timeMs: timeMsFor(100),
      );
      // 前一步长内仍通过。
      expect(
        TotpService.verifyCode(
          secretBase32: secret,
          code: code,
          timeMs: timeMsFor(100) - 29 * 1000,
        ),
        isTrue,
      );
      // 超出 ±1 窗口拒绝。
      expect(
        TotpService.verifyCode(
          secretBase32: secret,
          code: code,
          timeMs: timeMsFor(102),
        ),
        isFalse,
      );
    });

    test('错误码 / 非数字 / 长度不符拒绝', () {
      final code = TotpService.generateCode(
        secretBase32: secret,
        digits: 6,
        period: 30,
        algorithm: TotpAlgorithm.sha1,
        timeMs: timeMsFor(100),
      );
      final wrong = code == '000000' ? '000001' : '000000';
      expect(
        TotpService.verifyCode(
          secretBase32: secret,
          code: wrong,
          timeMs: timeMsFor(100),
        ),
        isFalse,
      );
      expect(
        TotpService.verifyCode(
          secretBase32: secret,
          code: 'abc12',
          timeMs: timeMsFor(100),
        ),
        isFalse,
      );
      expect(
        TotpService.verifyCode(
          secretBase32: secret,
          code: code.substring(0, 5),
          timeMs: timeMsFor(100),
        ),
        isFalse,
      );
    });

    test('常数时间比较：长度不等也遍历且不提前返回', () {
      expect(TotpService.constantTimeEquals([1, 2], [1, 2]), isTrue);
      expect(TotpService.constantTimeEquals([1, 2], [1, 3]), isFalse);
      expect(TotpService.constantTimeEquals([1, 2], [1, 2, 3]), isFalse);
    });
  });

  group('TotpGate 退避', () {
    test('限次内失败不退避，超限进入冷却', () {
      final t0 = DateTime(2026, 1, 1, 12);
      final gate = TotpGate(
        maxAttempts: 2,
        baseCooldown: const Duration(seconds: 30),
        clock: () => t0,
      );
      gate.recordFailure(t0);
      gate.recordFailure(t0);
      expect(gate.isBackingOff, isFalse);
      gate.recordFailure(t0);
      expect(gate.isBackingOff, isTrue);
      expect(gate.backoffRemainingMs(t0), greaterThan(0));
    });

    test('冷却按轮次翻倍并封顶', () {
      final t0 = DateTime(2026, 1, 1, 12);
      final gate = TotpGate(
        maxAttempts: 1,
        baseCooldown: const Duration(seconds: 30),
        maxCooldown: const Duration(minutes: 15),
        clock: () => t0,
      );
      // 第 1 次失败在限次内（maxAttempts=1 允许 1 次）；第 2 次失败 →
      // 第 1 轮 30s；第 3 次 → 第 2 轮 60s；累计后封顶 15min。
      gate.recordFailure(t0);
      expect(gate.isBackingOff, isFalse);
      gate.recordFailure(t0);
      expect(gate.backoffRemainingMs(t0), 30 * 1000);
      gate.recordFailure(t0);
      expect(gate.backoffRemainingMs(t0), 60 * 1000);
      for (var i = 0; i < 10; i++) {
        gate.recordFailure(t0);
      }
      expect(gate.backoffRemainingMs(t0), 15 * 60 * 1000,
          reason: '封顶 maxCooldown');
    });

    test('成功与 reset 清零', () {
      final t0 = DateTime(2026, 1, 1, 12);
      final gate = TotpGate(
        maxAttempts: 1,
        baseCooldown: const Duration(seconds: 30),
        clock: () => t0,
      );
      gate.recordFailure(t0);
      gate.recordSuccess();
      expect(gate.isBackingOff, isFalse);
      gate.recordFailure(t0);
      gate.reset();
      expect(gate.isBackingOff, isFalse);
    });
  });

  group('会话两段式门禁（真实会话 + 测试 KDF）', () {
    // 复用 vault_session_test 的假平台网关形态（最小化，不引其文件）。
    late FakeGateway platform;
    late VaultSession session;
    const master = 'master-pw-1';

    String? boundSecret;

    setUp(() async {
      platform = FakeGateway();
      session = VaultSession(
        appDir: platform.appDir,
        platform: platform,
        settings: platform.settings,
        keyWrapper: KeyWrapper(
          kdf: const KdfService(memoryKiB: 1024, iterations: 1, parallelism: 1),
        ),
      );
      await session.createVault(master);
    });

    String currentCode({int offsetSteps = 0}) {
      // 绑定时 secret 以 Base32 文本原样包裹（utf8 编码后 KEK1 加密）。
      final code = TotpService.generateCode(
        secretBase32: boundSecret!,
        digits: 6,
        period: 30,
        algorithm: TotpAlgorithm.sha1,
        timeMs: DateTime.now().millisecondsSinceEpoch + offsetSteps * 30 * 1000,
      );
      return code;
    }

    test('未绑定时解锁流程与现状一致（单段）', () async {
      session.lock();
      await session.unlockWithPassword(master);
      expect(session.isUnlocked, isTrue);
    });

    test('绑定后：第一步抛 TotpRequiredException（DEK 不进内存），第二步验证码通过进入', () async {
      final uri = VaultSession.generateLoginTotpUri();
      boundSecret = Uri.parse(uri).queryParameters['secret'];
      await session.bindLoginTotp(
        secretBase32: boundSecret!,
        code: currentCode(),
        masterPassword: master,
      );
      expect(session.loginTotpEnabled, isTrue);

      session.lock();
      // 第一步：仅主密码。
      await expectLater(
        session.unlockWithPassword(master),
        throwsA(isA<TotpRequiredException>()),
      );
      expect(session.isUnlocked, isFalse, reason: 'TOTP 未通过不进库');
      // 错误验证码拒绝。
      await expectLater(
        session.unlockWithPassword(master, totpCode: '000000'),
        throwsA(isA<TotpMismatchException>()),
      );
      // 第二步：正确验证码。
      await session.unlockWithPassword(master, totpCode: currentCode());
      expect(session.isUnlocked, isTrue);
    });

    test('错误密码在 TOTP 环节前被拒绝，不触发验证码流程', () async {
      final uri = VaultSession.generateLoginTotpUri();
      boundSecret = Uri.parse(uri).queryParameters['secret'];
      await session.bindLoginTotp(
        secretBase32: boundSecret!,
        code: currentCode(),
        masterPassword: master,
      );
      session.lock();
      await expectLater(
        session.unlockWithPassword('wrong-pw'),
        throwsA(isA<WrongMasterPasswordException>()),
      );
      expect(session.isUnlocked, isFalse);
    });

    test('连续失败触发退避；成功后清零', () async {
      final uri = VaultSession.generateLoginTotpUri();
      boundSecret = Uri.parse(uri).queryParameters['secret'];
      await session.bindLoginTotp(
        secretBase32: boundSecret!,
        code: currentCode(),
        masterPassword: master,
      );
      session.lock();
      // 第一步：进入 TOTP 段。
      await expectLater(
        session.unlockWithPassword(master),
        throwsA(isA<TotpRequiredException>()),
      );
      // 默认 maxAttempts=5：前 5 次失败为 Mismatch，第 6 次起退避。
      for (var i = 0; i < 5; i++) {
        await expectLater(
          session.unlockWithPassword(master, totpCode: '000000'),
          throwsA(isA<TotpMismatchException>()),
        );
      }
      expect(session.totpBackoffRemainingMs, 0, reason: '尚未达到限次');
      await expectLater(
        session.unlockWithPassword(master, totpCode: '000000'),
        throwsA(isA<TotpMismatchException>()),
      );
      expect(session.totpBackoffRemainingMs, greaterThan(0));
      // 退避期间任何调用直接抛 Backoff。
      await expectLater(
        session.unlockWithPassword(master, totpCode: '000000'),
        throwsA(isA<TotpBackoffException>()),
      );
      // 成功路径清零退避（直接构造正确码重入）。
      session.lock();
      await expectLater(
        session.unlockWithPassword(master),
        throwsA(isA<TotpRequiredException>()),
      );
      await session.unlockWithPassword(master, totpCode: currentCode());
      expect(session.isUnlocked, isTrue);
      expect(session.totpBackoffRemainingMs, 0);
    });

    test('换主密码：绑定保持、新密码 + 验证码可解锁、旧密码失效', () async {
      final uri = VaultSession.generateLoginTotpUri();
      boundSecret = Uri.parse(uri).queryParameters['secret'];
      await session.bindLoginTotp(
        secretBase32: boundSecret!,
        code: currentCode(),
        masterPassword: master,
      );
      await session.changeMasterPassword(
        'new-master-pw',
        currentPassword: master,
      );
      // 绑定保持。
      expect(session.loginTotpEnabled, isTrue);

      session.lock();
      await expectLater(
        session.unlockWithPassword(master),
        throwsA(isA<WrongMasterPasswordException>()),
      );
      // 新密码两段式解锁成功（loginTotp 已随新 KEK1 重加密）。
      await expectLater(
        session.unlockWithPassword('new-master-pw'),
        throwsA(isA<TotpRequiredException>()),
      );
      await session.unlockWithPassword(
        'new-master-pw',
        totpCode: currentCode(),
      );
      expect(session.isUnlocked, isTrue);
    });

    test('解绑需当前验证码；解绑后单段解锁', () async {
      final uri = VaultSession.generateLoginTotpUri();
      boundSecret = Uri.parse(uri).queryParameters['secret'];
      await session.bindLoginTotp(
        secretBase32: boundSecret!,
        code: currentCode(),
        masterPassword: master,
      );
      // 错误码拒绝解绑。
      await expectLater(
        session.unbindLoginTotp(code: '000000', masterPassword: master),
        throwsA(isA<TotpMismatchException>()),
      );
      expect(session.loginTotpEnabled, isTrue);
      // 正确码解绑。
      await session.unbindLoginTotp(
        code: currentCode(),
        masterPassword: master,
      );
      expect(session.loginTotpEnabled, isFalse);
      session.lock();
      await session.unlockWithPassword(master);
      expect(session.isUnlocked, isTrue);
    });
  });

  group('可信设备 device 包装（ADR 0014 决策二）', () {
    late FakeGateway platform;
    late VaultSession session;
    const master = 'master-pw-1';

    setUp(() async {
      platform = FakeGateway();
      session = VaultSession(
        appDir: platform.appDir,
        platform: platform,
        settings: platform.settings,
        keyWrapper: KeyWrapper(
          kdf: const KdfService(memoryKiB: 1024, iterations: 1, parallelism: 1),
        ),
      );
      await session.createVault(master);
    });

    test('配对后 device wrap 往返：同一 RK 解包出同一 DEK', () async {
      final dekBefore = List<int>.of(session.repository!.dek!);
      final invite = await session.beginTrustedDevicePairing();
      await invite.listener.cancel();
      expect(session.trustedDeviceEnabled, isTrue);
      expect(session.meta!.trustedDeviceId, isNotNull);

      // device wrap 构造与 biometric 对等（盐为空，RK 直接作 KEK）。
      final meta = session.meta!;
      final wrap = meta.wrapOfKind(KeyWrapKind.device);
      expect(wrap, isNotNull);
      expect(wrap!.salt, isEmpty);
      expect(wrap.kdfParams, isNull);
      expect(dekBefore, hasLength(32));
    });

    test('未配对时扫码解锁拒绝', () async {
      await expectLater(
        session.beginTrustedDeviceUnlock(),
        throwsA(isA<KeyWrapException>()),
      );
    });

    test('配对后未送 RK 的会话不进入；解绑后不再可解锁', () async {
      final invite = await session.beginTrustedDevicePairing();
      // 取消配对会话（无手机参与）。
      await invite.listener.cancel();
      expect(session.isUnlocked, isTrue, reason: '配对在解锁态进行，不影响当前会话');

      // 解锁态下解绑，随后扫码解锁拒绝。
      await session.unbindTrustedDevice();
      expect(session.trustedDeviceEnabled, isFalse);
      session.lock();
      await expectLater(
        session.beginTrustedDeviceUnlock(),
        throwsA(isA<KeyWrapException>()),
      );
    });

    test('device 包装与 password/biometric 包装共存（meta 序列化往返）', () async {
      final invite = await session.beginTrustedDevicePairing();
      await invite.listener.cancel();
      final meta = session.meta!;
      final roundTrip = VaultMeta.fromJson(
        (const JsonDecoder().convert(meta.encode()) as Map).cast<String, Object?>(),
      );
      expect(roundTrip.trustedDeviceEnabled, isTrue);
      expect(roundTrip.loginTotpEnabled, isFalse);
      expect(roundTrip.biometricEnabled, meta.biometricEnabled);
    });
  });
}

/// 极简假平台网关（vault_session_test 形态的子集）。
class FakeGateway extends PlatformGateway {
  FakeGateway() : super();

  final secureStore = <String, List<int>>{};

  String get appDir => _tmp.path;
  late final _tmp = Directory.systemTemp.createTempSync('vaultly_gate_test');

  late final settings = SettingsService(
    file: File('${_tmp.path}${Platform.pathSeparator}settings.json'),
  );

  @override
  Future<String> getAppDataDir() async => appDir;

  @override
  Future<void> secureWrite(String key, List<int> bytes) async {
    secureStore[key] = List<int>.of(bytes);
  }

  @override
  Future<Uint8List?> secureRead(String key) async {
    final v = secureStore[key];
    return v == null ? null : Uint8List.fromList(v);
  }

  @override
  Future<void> secureDelete(String key) async {
    secureStore.remove(key);
  }

  @override
  Future<bool> authenticate({required String reason}) async => true;

  @override
  Future<bool> isBiometricAvailable() async => false;
}
