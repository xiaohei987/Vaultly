import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/entry_filter.dart';
import '../models/lan_sync_models.dart';
import '../services/clipboard_service.dart';
import '../services/crypto/key_wrapper.dart' show KeyWrapException;
import '../services/keepass/lan_sync_service.dart';
import '../services/platform/platform_channels.dart';
import '../services/settings_service.dart';
import '../services/vault_repository.dart' show VaultRepository;
import '../services/vault_session.dart';
import '../services/vault_store.dart' show VaultState;
import '../services/weak_password.dart';

export '../models/entry_filter.dart';
export '../models/lan_sync_models.dart';
export '../services/vault_repository.dart' show VaultRepository, VaultSnapshot;
export '../services/crypto/key_wrapper.dart' show KeyWrapException, VaultMeta;
export '../services/vault_session.dart'
    show
        EntryPalette,
        TotpBackoffException,
        TotpMismatchException,
        TotpRequiredException,
        TrustedDeviceInvitation,
        VaultSession;
export '../services/weak_password.dart'
    show WeakPasswordDetector, WeakPasswordResult;

/// 全局导航器 Key（锁定时清空其上路由，防止明文页面残留）。
final appNavigatorKey = GlobalKey<NavigatorState>();

/// 平台通道网关。
final platformGatewayProvider = Provider<PlatformGateway>(
  (ref) => PlatformGateway(),
);

/// 剪贴板服务（应用级单例）。
final clipboardServiceProvider = Provider<ClipboardService>(
  (ref) => ClipboardService(),
);

/// 应用数据目录（异步初始化一次）。
final appDirProvider = FutureProvider<String>((ref) async {
  return ref.read(platformGatewayProvider).getAppDataDir();
});

/// 设置服务（依赖应用目录）。
final settingsProvider = FutureProvider<SettingsService>((ref) async {
  final dir = await ref.watch(appDirProvider.future);
  final service = SettingsService(
    file: File('$dir${Platform.pathSeparator}settings.json'),
  );
  await service.load();
  // 剪贴板自动清空时长随设置加载同步到服务单例（features/0001）。
  ref.read(clipboardServiceProvider).defaultSeconds =
      service.clipboardClearSeconds;
  return service;
});

/// 库会话（依赖应用目录与设置）。
final vaultSessionProvider = FutureProvider<VaultSession>((ref) async {
  final dir = await ref.watch(appDirProvider.future);
  final settings = await ref.watch(settingsProvider.future);
  return VaultSession(
    appDir: dir,
    platform: ref.read(platformGatewayProvider),
    settings: settings,
  );
});

/// 会话阶段。
enum AppPhase { loading, noVault, locked, unlocked }

/// 会话状态（phase + 提示信息）。
class SessionState {
  const SessionState({
    required this.phase,
    this.error,
    this.awaitingTotp = false,
    this.totpBackoffMs = 0,
  });

  final AppPhase phase;
  final String? error;

  /// 登录二次验证两段式进行中（ADR 0014）：主密码已验证、等待 TOTP 输入。
  /// 主密码错误 / 解锁完成 / 锁定时复位为 false。
  final bool awaitingTotp;

  /// TOTP 退避剩余毫秒数（解锁页据此倒计时禁用）。
  final int totpBackoffMs;

  SessionState copyWith({
    AppPhase? phase,
    String? error,
    bool clearError = false,
    bool? awaitingTotp,
    int? totpBackoffMs,
  }) {
    return SessionState(
      phase: phase ?? this.phase,
      error: clearError ? null : (error ?? this.error),
      awaitingTotp: awaitingTotp ?? this.awaitingTotp,
      totpBackoffMs: totpBackoffMs ?? this.totpBackoffMs,
    );
  }
}

/// 会话控制器：启动引导 / 解锁 / 锁定 / 创建库。
class SessionController extends Notifier<SessionState> {
  @override
  SessionState build() {
    _bootstrap();
    return const SessionState(phase: AppPhase.loading);
  }

  VaultSession? _session;

  Future<void> _bootstrap() async {
    try {
      final session = await ref.read(vaultSessionProvider.future);
      _session = session;
      if (!session.hasVault) {
        state = const SessionState(phase: AppPhase.noVault);
      } else {
        // features/0006：进入锁定相位前预载 vault meta，
        // 使解锁页首帧即可判定生物识别是否可用（无需先解锁一次）。
        session.ensureMetaLoaded();
        ref.invalidate(unlockGateProvider);
        state = const SessionState(phase: AppPhase.locked);
      }
    } on Object catch (e) {
      state = SessionState(phase: AppPhase.noVault, error: e.toString());
    }
  }

  Future<void> refresh() async {
    await _bootstrap();
  }

  /// 创建新库（引导页：设置主密码 + ADR 0006 无找回告知）。
  Future<bool> createVault(String password) async {
    final session = _session;
    if (session == null) {
      return false;
    }
    try {
      await session.createVault(password);
      _resumeLanSyncIfRunning();
      state = const SessionState(phase: AppPhase.unlocked);
      return true;
    } on Object catch (e) {
      state = SessionState(phase: AppPhase.noVault, error: e.toString());
      return false;
    }
  }

  /// 首次使用：从加密备份建库（features/0002 恢复入口）。
  /// 快照解密校验由调用方完成；主密码采用备份文件自身的主密码。
  Future<bool> createVaultFromBackup(
    VaultState replacement,
    String password,
  ) async {
    final session = _session;
    if (session == null) {
      return false;
    }
    try {
      await session.createVaultFromBackup(replacement, password);
      _resumeLanSyncIfRunning();
      state = const SessionState(phase: AppPhase.unlocked);
      return true;
    } on Object catch (e) {
      state = SessionState(phase: AppPhase.noVault, error: e.toString());
      return false;
    }
  }

  /// 主密码解锁（含登录二次验证两段式，ADR 0014）：
  /// - 未绑定：与原流程一致；
  /// - [TotpRequiredException]：主密码已验证，置 awaitingTotp 供解锁页
  ///   展示 TOTP 输入段（DEK 未进内存）；
  /// - [TotpBackoffException]：退避中，剩余毫秒数随状态下发。
  Future<bool> unlockWithPassword(String password, {String? totpCode}) async {
    final session = _session;
    if (session == null) {
      return false;
    }
    try {
      await session.unlockWithPassword(password, totpCode: totpCode);
      _resumeLanSyncIfRunning();
      state = const SessionState(phase: AppPhase.unlocked);
      return true;
    } on TotpRequiredException {
      state = SessionState(
        phase: AppPhase.locked,
        awaitingTotp: true,
        error: null,
      );
      return false;
    } on TotpBackoffException catch (e) {
      state = SessionState(
        phase: AppPhase.locked,
        awaitingTotp: true,
        totpBackoffMs: e.remainingMs,
        error: null,
      );
      return false;
    } on Object catch (e) {
      state = SessionState(
        phase: AppPhase.locked,
        error: e.toString(),
        totpBackoffMs: 0,
      );
      return false;
    }
  }

  /// 桌面扫码解锁（ADR 0014）：起一次性监听并返回二维码句柄。
  /// 失败抛 KeyWrapException（未配对 / 保活超期）。
  Future<TrustedDeviceInvitation> beginTrustedDeviceUnlock() async {
    final session = _session;
    if (session == null) {
      throw const KeyWrapException('会话未就绪');
    }
    return session.beginTrustedDeviceUnlock();
  }

  /// 桌面可信设备配对（解锁态，设置页发起，ADR 0014）。
  Future<TrustedDeviceInvitation> beginTrustedDevicePairing() async {
    final session = _session;
    if (session == null) {
      throw StateError('会话未就绪');
    }
    return session.beginTrustedDevicePairing();
  }

  /// 桌面解绑可信设备（解锁态，设置页发起）。
  Future<void> unbindTrustedDevice() async {
    final session = _session;
    if (session == null) {
      return;
    }
    await session.unbindTrustedDevice();
  }

  /// 无异常状态码的提示（扫码解锁取消等，仅本周期展示）。
  void setTransientError(String message) {
    state = state.copyWith(error: message);
  }

  /// 生物识别解锁（ADR 0005：认证绑定 RK 解包）。
  /// features/0006：用户取消 / 认证失败 / 设备不可用静默回落主密码，
  /// 不设置错误横幅（用户主动取消不视为异常）。
  Future<bool> unlockWithBiometrics() async {
    final session = _session;
    if (session == null) {
      return false;
    }
    try {
      await session.unlockWithBiometrics();
      _resumeLanSyncIfRunning();
      state = const SessionState(phase: AppPhase.unlocked);
      return true;
    } on Object catch (_) {
      state = const SessionState(phase: AppPhase.locked);
      return false;
    }
  }

  /// 锁定（手动 / 自动锁定计时触发）。
  void lock() {
    // features/0007 / changes/0026：锁库不停服——局域网同步随进程持续
    // 运行，库锁定期间托管副本仍可读（仅 KDBX 密文）、写入被拒绝；
    // 解锁后由 unlock 路径经 LanSyncController.resume 自动重绑恢复。
    _session?.lock();
    ref.read(clipboardServiceProvider).clearNow();
    ref.invalidate(unlockGateProvider);
    state = const SessionState(phase: AppPhase.locked);
  }

  /// 解锁 / 建库后恢复局域网同步（changes/0026 锁库保持运行）：
  /// 服务仍在运行时重绑解锁后的新仓库实例；未运行时为 no-op。
  void _resumeLanSyncIfRunning() {
    unawaited(ref.read(lanSyncControllerProvider.notifier).resume());
  }

  VaultSession? get session => _session;
}

final sessionProvider = NotifierProvider<SessionController, SessionState>(
  SessionController.new,
);

/// 锁定页解锁方式门控状态（features/0006）。
class UnlockGate {
  const UnlockGate({
    required this.biometricAvailable,
    required this.keepAliveExpired,
  });

  /// 设备当前具备可用的生物识别（指纹 / 人脸，系统级判定）。
  final bool biometricAvailable;

  /// 主密码 72 小时保活窗口已超期（无记录视为超期）。
  final bool keepAliveExpired;
}

/// 锁定页门控状态（features/0006）：是否展示生物识别按钮与自动调起
/// 由本状态 + `session.meta.biometricEnabled` 共同决定；进入锁定相位时
/// 由 SessionController 刷新，避免读到上一次锁定周期的过期判定。
final unlockGateProvider = FutureProvider<UnlockGate>((ref) async {
  final settings = await ref.watch(settingsProvider.future);
  await ref.watch(vaultSessionProvider.future);
  final available = await ref
      .read(platformGatewayProvider)
      .isBiometricAvailable();
  return UnlockGate(
    biometricAvailable: available,
    keepAliveExpired: settings.masterPasswordKeepAliveExpired,
  );
});

/// 当前条目列表过滤条件。
class FilterController extends Notifier<EntryFilter> {
  @override
  EntryFilter build() => const EntryFilter();

  void update(EntryFilter filter) => state = filter;

  void clear() => state = const EntryFilter();
}

final entryFilterProvider = NotifierProvider<FilterController, EntryFilter>(
  FilterController.new,
);

/// 桌面主界面当前选中条目（features/0009）：侧栏 / 列表 / 详情面板 /
/// 编辑对话框跨组件共享；null 表示详情面板回落空态。条目被删除 /
/// 恢复后由详情面板与桌面壳负责置回 null。
class SelectedEntryController extends Notifier<String?> {
  @override
  String? build() => null;

  void select(String? id) => state = id;
}

final selectedEntryIdProvider =
    NotifierProvider<SelectedEntryController, String?>(
      SelectedEntryController.new,
    );

/// 自动锁定分钟数（从设置读取；0 表示切后台立即锁定）。
final autoLockMinutesProvider = FutureProvider<int>((ref) async {
  final settings = await ref.watch(settingsProvider.future);
  return settings.autoLockMinutes;
});

/// 剪贴板自动清空秒数。
final clipboardSecondsProvider = FutureProvider<int>((ref) async {
  final settings = await ref.watch(settingsProvider.future);
  return settings.clipboardClearSeconds;
});

/// 弱密码检测器（无状态；页面经此引用，pages 不直接 import services）。
final weakPasswordDetectorProvider = Provider<WeakPasswordDetector>(
  (ref) => const WeakPasswordDetector(),
);

/// 主题模式控制器：设置加载后映射生效，应用内切换即时持久化。
class ThemeModeController extends Notifier<ThemeMode> {
  @override
  ThemeMode build() {
    final settings = ref.watch(settingsProvider).value;
    if (settings == null) {
      return ThemeMode.system;
    }
    return _fromCode(settings.themeMode);
  }

  /// 切换并写入设置文件。
  Future<void> setMode(ThemeMode mode) async {
    final settings = ref.read(settingsProvider).value;
    if (settings == null) {
      return;
    }
    settings.themeMode = _codeOf(mode);
    await settings.save();
    state = mode;
  }

  static ThemeMode _fromCode(int code) => switch (code) {
    1 => ThemeMode.light,
    2 => ThemeMode.dark,
    _ => ThemeMode.system,
  };

  static int _codeOf(ThemeMode mode) => switch (mode) {
    ThemeMode.light => 1,
    ThemeMode.dark => 2,
    ThemeMode.system => 0,
  };
}

final themeModeProvider = NotifierProvider<ThemeModeController, ThemeMode>(
  ThemeModeController.new,
);

/// 局域网同步服务实例（features/0007；应用级单例）。
final lanSyncServiceProvider = Provider<LanSyncService>((ref) {
  final service = LanSyncService();
  ref.onDispose(() => unawaited(service.dispose()));
  return service;
});

/// 局域网同步运行状态（features/0007）。
class LanSyncState {
  const LanSyncState({
    this.running = false,
    this.address,
    this.username,
    this.token,
    this.setupUrl,
    this.error,
    this.busy = false,
    this.progress = const LanSyncProgress(),
    this.addresses = const [],
    this.pendingUploadIds = const [],
  });

  /// 服务运行中。
  final bool running;

  /// 服务地址（`http://IP:端口/vaultly.kdbx`）。
  final String? address;

  /// 配对用户名。
  final String? username;

  /// 配对令牌（仅内存展示；跨重启复用，修改库密码才轮换，changes/0028）。
  final String? token;

  /// 扫码配置引导页链接（二维码编码对象；免凭据打开引导页，一次覆盖下载
  /// 导入与持续同步配置两条路径，changes/0024；仅内存展示，停止即失效）。
  final String? setupUrl;

  /// 最近一次操作错误提示（不含敏感内容）。
  final String? error;

  /// 开启 / 关闭过渡中。
  final bool busy;
  final LanSyncProgress progress;
  final List<String> addresses;
  final List<String> pendingUploadIds;

  bool get hasCredentials => running && username != null && token != null;

  LanSyncState copyWith({
    bool? running,
    String? address,
    String? username,
    String? token,
    String? setupUrl,
    String? error,
    bool clearError = false,
    bool? busy,
  }) {
    return LanSyncState(
      running: running ?? this.running,
      address: address ?? this.address,
      username: username ?? this.username,
      token: token ?? this.token,
      setupUrl: setupUrl ?? this.setupUrl,
      error: clearError ? null : (error ?? this.error),
      busy: busy ?? this.busy,
      progress: progress,
      addresses: addresses,
      pendingUploadIds: pendingUploadIds,
    );
  }
}

/// 局域网同步控制器：opt-in 开关、凭据生成与生命周期。锁库保持运行
/// （changes/0026）；开启即持久化库密码凭据、会话令牌与启用标记，解锁后
/// 自动恢复（changes/0027，ADR 0012）；重启后复用同一端口与令牌，IP 和端口不变时
/// 客户端原连接继续有效（changes/0028）。令牌仅在「修改库密码」时轮换
/// （用户确认的产品语义）：手动关闭保留令牌，重新开启沿用。库密码与令牌
/// 随加密库落盘（主密码门禁），设置文件只存非敏感启用标记与端口。
class LanSyncController extends Notifier<LanSyncState> {
  @override
  LanSyncState build() {
    final service = ref.read(lanSyncServiceProvider);
    final sub = service.events.listen((_) {
      if (ref.mounted) _syncState();
    });
    ref.onDispose(() => unawaited(sub.cancel()));
    return const LanSyncState();
  }

  void _syncState({bool? busy}) {
    final service = ref.read(lanSyncServiceProvider);
    state = LanSyncState(
      running: service.isRunning,
      address: service.serviceAddress,
      username: service.isRunning ? service.username : null,
      token: service.isRunning ? service.token : null,
      setupUrl: service.setupUrl,
      progress: service.progress,
      addresses: service.addresses,
      pendingUploadIds: service.pendingUploads.map((p) => p.id).toList(),
      busy: busy ?? state.busy,
    );
  }

  Future<void> refreshNetwork() async {
    final service = ref.read(lanSyncServiceProvider);
    if (service.isRunning) await service.refreshAddresses();
  }

  void selectAddress(String address) =>
      ref.read(lanSyncServiceProvider).selectAddress(address);

  Future<void> retryExport() => ref.read(lanSyncServiceProvider).retryExport();

  Future<LanSyncConflictPreview> previewConflict(String id) =>
      ref.read(lanSyncServiceProvider).previewConflict(id);

  Future<String?> resolveConflict(
    LanSyncConflictPreview preview,
    Map<String, bool> choices,
  ) => ref.read(lanSyncServiceProvider).resolveConflict(preview, choices);

  /// 开启服务。失败返回错误消息（供 UI 展示），成功返回 null。
  /// 错误消息为固定文案，不透出内部异常细节。
  ///
  /// 成功即持久化（changes/0027 / 0028）：库密码凭据与 WebDAV 会话令牌
  /// 写入加密库（主密码门禁），启用标记与实际绑定端口写入设置文件——
  /// 重启后复用同一端口与令牌，IP 和端口不变时客户端原连接继续有效。
  Future<String?> start(String libraryPassword) async {
    final session = ref.read(vaultSessionProvider).value;
    final repo = session?.repository;
    if (repo == null || !repo.isUnlocked) {
      return '账号库未解锁';
    }
    state = state.copyWith(error: null, busy: true, clearError: true);
    final service = ref.read(lanSyncServiceProvider);
    final settings = ref.read(settingsProvider).value;
    final preferredPort = settings?.lanSyncPort ?? LanSyncService.defaultPort;
    try {
      await service.start(
        repository: repo,
        libraryPassword: libraryPassword,
        sessionToken: repo.lanSyncToken,
        downloadToken: repo.lanSyncDownloadToken,
        preferredPort: preferredPort,
      );
    } on Object catch (e) {
      // 诊断只记异常类型，不记消息（消息可能携带环境细节；类型足以定位根因）。
      debugPrint('局域网同步开启失败: ${e.runtimeType}');
      state = const LanSyncState(error: '局域网同步开启失败：服务端口不可用');
      return '局域网同步开启失败：服务端口不可用';
    }
    await _persistCredential(
      repo,
      libraryPassword,
      token: service.token,
      downloadToken: service.downloadToken,
    );
    // 回写实际绑定端口（端口冲突顺延后与持久化值可能不同），保持客户端
    // 地址稳定；首次开启时该回写落定默认端口。
    if (settings != null && service.port != settings.lanSyncPort) {
      settings.lanSyncPort = service.port;
      try {
        await settings.save();
      } on Object catch (_) {}
    }
    _syncState(busy: false);
    return null;
  }

  /// 持久化启用标记与全部同步凭据（库密码 + WebDAV 会话令牌，changes/0028）。
  /// 持久化失败不回滚本次运行（服务已在托管），仅影响下次重启的自动恢复；
  /// 凭据缺失场景由 resume 自愈兜底。
  Future<void> _persistCredential(
    VaultRepository repo,
    String password, {
    required String token,
    required String downloadToken,
  }) async {
    try {
      await repo.setLanSyncPassword(password);
      await repo.setLanSyncTokens(token: token, downloadToken: downloadToken);
    } on Object catch (_) {
      // 库写盘失败：本次运行不受影响，重启后凭据缺失由自愈清理标记。
    }
    try {
      final settings = ref.read(settingsProvider).value;
      if (settings != null) {
        settings.lanSyncEnabled = true;
        await settings.save();
      }
    } on Object catch (_) {}
  }

  /// 清除持久化的启用标记与库密码凭据（手动关闭 / 修改密码重置共用）。
  /// 凭据须在库解锁时可清；库已锁定（异常时序）则保留，待下次解锁由
  /// resume 的自愈逻辑按标记处置。
  /// 清除持久化的启用标记与库密码凭据；[rotateTokens] 为 true 时连同
  /// 会话令牌一并清除（修改库密码轮换语义，changes/0028：令牌仅在改密
  /// 时轮换）。凭据须在库解锁时可清；库已锁定（异常时序）则保留，待
  /// 下次解锁由 resume 的自愈逻辑按标记处置。
  Future<void> _clearPersistedCredential({bool rotateTokens = false}) async {
    try {
      final settings = ref.read(settingsProvider).value;
      if (settings != null) {
        settings.lanSyncEnabled = false;
        await settings.save();
      }
    } on Object catch (_) {}
    final repo = ref.read(vaultSessionProvider).value?.repository;
    if (repo != null && repo.isUnlocked) {
      try {
        await repo.setLanSyncPassword(null);
        if (rotateTokens) {
          await repo.setLanSyncTokens(token: null, downloadToken: null);
          await repo.mutateState((s) => s.pendingLanSyncUploads.clear());
        }
      } on Object catch (_) {}
    }
  }

  /// 关闭服务（手动关闭；[rotateTokens] 为 true 时同时轮换会话令牌，
  /// 仅「修改库密码」流程使用——令牌只在改密时轮换，changes/0028）。
  /// 失败静默——停止失败仅影响端口释放。手动关闭保留持久化令牌：
  /// 重新开启后 KeePass 客户端原配置继续有效。
  Future<void> stop({bool rotateTokens = false}) async {
    if (ref.read(lanSyncServiceProvider).isRunning) {
      try {
        await ref.read(lanSyncServiceProvider).stop();
      } on Object catch (_) {
        // 服务已不健康（端口异常关闭等）：状态仍复位，凭据引用一并丢弃。
      }
    }
    state = const LanSyncState();
    await _clearPersistedCredential(rotateTokens: rotateTokens);
  }

  /// 解锁 / 建库后恢复同步：
  /// - 服务运行中（changes/0026 锁库保持运行）→ 重绑新仓库实例继续同步；
  ///   换库（恢复备份）重置过库内凭据时，用服务仍持有的库密码回写；
  /// - 服务未运行且已启用（changes/0027 跨重启自动恢复）→ 以库内凭据
  ///   自动重启；凭据缺失（恢复备份 / 数据异常）时自愈清除启用标记。
  Future<void> resume() async {
    final service = ref.read(lanSyncServiceProvider);
    final repo = ref.read(vaultSessionProvider).value?.repository;
    if (repo == null || !repo.isUnlocked) {
      return;
    }
    if (service.isRunning) {
      await service.rebind(repo);
      final password = service.libraryPassword;
      if (password != null && repo.lanSyncPassword == null) {
        await _persistCredential(
          repo,
          password,
          token: service.token,
          downloadToken: service.downloadToken,
        );
      }
      return;
    }
    final settings = ref.read(settingsProvider).value;
    if (settings == null || !settings.lanSyncEnabled) {
      return;
    }
    final password = repo.lanSyncPassword;
    if (password == null || password.isEmpty) {
      // 凭据缺失：自愈清除标记回到关闭态，避免「开着却永远恢复不了」。
      settings.lanSyncEnabled = false;
      try {
        await settings.save();
      } on Object catch (_) {}
      return;
    }
    await start(password);
  }
}

final lanSyncControllerProvider =
    NotifierProvider<LanSyncController, LanSyncState>(LanSyncController.new);
