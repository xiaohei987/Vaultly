import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vaultly/services/crypto/kdf.dart';
import 'package:vaultly/services/crypto/key_wrapper.dart';
import 'package:vaultly/services/keepass/lan_sync_service.dart';
import 'package:vaultly/services/platform/platform_channels.dart';
import 'package:vaultly/services/settings_service.dart';
import 'package:vaultly/state/providers.dart';

/// 局域网同步跨重启自动恢复与凭据持久化验收（changes/0027 / ADR 0012）：
/// - 开启即持久化：库密码凭据写入加密库 + 启用标记写入设置文件（落盘可验）；
/// - 重启后解锁自动恢复：未运行 + 已启用 + 库内凭据可用 → 自动重启同步；
/// - 自愈：启用标记在而凭据缺失（如恢复备份换库）→ 清除标记回到关闭态；
/// - 换库重绑回写：服务运行中凭据被重置（恢复备份路径）→ 重绑后以服务
///   持有的库密码回填库内凭据，保持「启用中 ⟹ 库内凭据可用」一致；
/// - 手动关闭：停服并同步清除持久化凭据与启用标记。
void main() {
  const masterPassword = 'master-pw-1';
  const libraryPassword = 'sync-lib-pw';

  late Directory tmp;
  late _FakeGateway platform;
  late SettingsService settings;
  late VaultSession session;
  late ProviderContainer container;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('vaultly_lan_resume_test');
    platform = _FakeGateway(appDir: tmp.path);
    settings = SettingsService(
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
    await session.createVault(masterPassword);
    container = ProviderContainer(overrides: [
      vaultSessionProvider.overrideWith((ref) async => session),
      settingsProvider.overrideWith((ref) async => settings),
    ]);
    // 控制器经 AsyncValue.value 同步读取会话与设置：先预热确保加载完成
    //（真实应用中这两个 provider 在解锁前早已就绪）。
    await container.read(vaultSessionProvider.future);
    await container.read(settingsProvider.future);
  });

  tearDown(() async {
    await container.read(lanSyncControllerProvider.notifier).stop();
    container.dispose();
    await session.repository?.dispose();
    tmp.deleteSync(recursive: true);
  });

  LanSyncController controller() =>
      container.read(lanSyncControllerProvider.notifier);
  LanSyncService service() => container.read(lanSyncServiceProvider);

  test('开启即持久化：凭据写入加密库，启用标记写入设置文件并落盘', () async {
    final error = await controller().start(libraryPassword);
    expect(error, isNull);
    expect(service().isRunning, isTrue);
    expect(session.repository!.lanSyncPassword, libraryPassword);
    expect(settings.lanSyncEnabled, isTrue);

    // 设置文件确实落盘（新实例重读）。
    final reloaded = SettingsService(
      file: File('${tmp.path}${Platform.pathSeparator}settings.json'),
    );
    await reloaded.load();
    expect(reloaded.lanSyncEnabled, isTrue);
  });

  test('重启后解锁自动恢复：未运行 + 已启用 + 凭据在 → 以凭据自动开启，'
      '端口与令牌跨重启复用（changes/0028）', () async {
    // 模拟上一次会话开启后进程退出：持久化状态在、服务不在。
    await session.repository!.setLanSyncPassword(libraryPassword);
    await session.repository!
        .setLanSyncTokens(token: 'c' * 32, downloadToken: 'd' * 32);
    settings.lanSyncEnabled = true;
    await settings.save();
    expect(service().isRunning, isFalse);

    await controller().resume();

    expect(service().isRunning, isTrue, reason: '解锁后凭库内凭据自动恢复');
    expect(controller().state.running, isTrue);
    // 连接参数跨重启稳定：KeePass 端已配置的远程位置无需重新添加。
    expect(service().token, 'c' * 32, reason: '会话令牌跨重启复用');
    expect(service().downloadToken, 'd' * 32, reason: '下载令牌跨重启复用');
    expect(controller().state.token, 'c' * 32);
    expect(settings.lanSyncPort, service().port,
        reason: '实际绑定端口回写持久化');
    expect(controller().state.setupUrl, isNotNull);
  });

  test('自愈：启用标记在而凭据缺失 → 清除标记回到关闭态', () async {
    settings.lanSyncEnabled = true;
    await settings.save();
    expect(session.repository!.lanSyncPassword, isNull);

    await controller().resume();

    expect(service().isRunning, isFalse);
    expect(settings.lanSyncEnabled, isFalse);
    expect(controller().state.running, isFalse);
  });

  test('换库重绑回写：服务运行中凭据被重置 → 重绑后以持有密码回填', () async {
    await controller().start(libraryPassword);
    expect(service().isRunning, isTrue);
    // 模拟恢复备份换库：库状态被整体替换、凭据字段被重置。
    await session.repository!.setLanSyncPassword(null);

    await controller().resume();

    expect(service().isRunning, isTrue, reason: '运行中走重绑分支不停服');
    expect(session.repository!.lanSyncPassword, libraryPassword,
        reason: '以服务持有的库密码回写凭据');
    expect(settings.lanSyncEnabled, isTrue);
  });

  test('手动关闭：停服并清除库密码与标记，但保留会话令牌（changes/0028：'
      '令牌仅在改密时轮换）', () async {
    await controller().start(libraryPassword);
    expect(service().isRunning, isTrue);
    final tokenBefore = session.repository!.lanSyncToken;
    final downloadBefore = session.repository!.lanSyncDownloadToken;
    expect(tokenBefore, isNotNull);

    await controller().stop();

    expect(service().isRunning, isFalse);
    expect(controller().state.running, isFalse);
    expect(session.repository!.lanSyncPassword, isNull);
    expect(settings.lanSyncEnabled, isFalse);
    // 令牌保留：重新开启后 KeePass 端原配置继续有效。
    expect(session.repository!.lanSyncToken, tokenBefore);
    expect(session.repository!.lanSyncDownloadToken, downloadBefore);

    // 重新开启（沿用保留的令牌）。
    await controller().start(libraryPassword);
    expect(service().isRunning, isTrue);
    expect(service().token, tokenBefore, reason: '手动开关不轮换令牌');
  });

  test('修改库密码轮换：rotateTokens 停止时清除令牌，重新开启生成新令牌', () async {
    await controller().start(libraryPassword);
    final tokenBefore = session.repository!.lanSyncToken;
    expect(tokenBefore, isNotNull);

    await session.repository!.savePendingLanSyncUpload(const PendingLanSyncUpload(
        id: 'pending', content: 'ciphertext', createdAt: 1));
    await controller().stop(rotateTokens: true);
    expect(session.repository!.pendingLanSyncUploads, isEmpty);

    expect(session.repository!.lanSyncPassword, isNull);
    expect(session.repository!.lanSyncToken, isNull);
    expect(session.repository!.lanSyncDownloadToken, isNull);
    expect(settings.lanSyncEnabled, isFalse);

    // 重新开启：生成全新令牌并持久化（改密轮换语义）。
    await controller().start(libraryPassword);
    expect(service().isRunning, isTrue);
    expect(service().token, isNot(tokenBefore), reason: '改密后令牌轮换');
    expect(session.repository!.lanSyncToken, service().token);
    expect(session.repository!.lanSyncDownloadToken, service().downloadToken);
  });
}

/// 平台通道假实现（同 vault_session_test）：内存安全存储，生物识别不可用
/// 以跳过自动启用分支（与本验收无关）。
class _FakeGateway extends PlatformGateway {
  _FakeGateway({required this.appDir});

  final String appDir;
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
  Future<bool> authenticate({required String reason}) async => false;

  @override
  Future<bool> isBiometricAvailable() async => false;
}
