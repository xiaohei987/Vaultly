import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/entry_filter.dart';
import '../services/clipboard_service.dart';
import '../services/platform/platform_channels.dart';
import '../services/settings_service.dart';
import '../services/vault_session.dart';
import '../services/vault_store.dart' show VaultState;
import '../services/weak_password.dart';

export '../models/entry_filter.dart';
export '../services/vault_repository.dart' show VaultRepository, VaultSnapshot;
export '../services/vault_session.dart' show EntryPalette, VaultSession;
export '../services/weak_password.dart'
    show WeakPasswordDetector, WeakPasswordResult;

/// 全局导航器 Key（锁定时清空其上路由，防止明文页面残留）。
final appNavigatorKey = GlobalKey<NavigatorState>();

/// 平台通道网关。
final platformGatewayProvider =
    Provider<PlatformGateway>((ref) => PlatformGateway());

/// 剪贴板服务（应用级单例）。
final clipboardServiceProvider =
    Provider<ClipboardService>((ref) => ClipboardService());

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
  ref.read(clipboardServiceProvider).defaultSeconds = service.clipboardClearSeconds;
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
  const SessionState({required this.phase, this.error});

  final AppPhase phase;
  final String? error;

  SessionState copyWith({AppPhase? phase, String? error, bool clearError = false}) {
    return SessionState(
      phase: phase ?? this.phase,
      error: clearError ? null : (error ?? this.error),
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
      state = const SessionState(phase: AppPhase.unlocked);
      return true;
    } on Object catch (e) {
      state = SessionState(phase: AppPhase.noVault, error: e.toString());
      return false;
    }
  }

  /// 主密码解锁。
  Future<bool> unlockWithPassword(String password) async {
    final session = _session;
    if (session == null) {
      return false;
    }
    try {
      await session.unlockWithPassword(password);
      state = const SessionState(phase: AppPhase.unlocked);
      return true;
    } on Object catch (e) {
      state = SessionState(phase: AppPhase.locked, error: e.toString());
      return false;
    }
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
      state = const SessionState(phase: AppPhase.unlocked);
      return true;
    } on Object catch (_) {
      state = const SessionState(phase: AppPhase.locked);
      return false;
    }
  }

  /// 锁定（手动 / 自动锁定计时触发）。
  void lock() {
    _session?.lock();
    ref.read(clipboardServiceProvider).clearNow();
    ref.invalidate(unlockGateProvider);
    state = const SessionState(phase: AppPhase.locked);
  }

  VaultSession? get session => _session;
}

final sessionProvider =
    NotifierProvider<SessionController, SessionState>(SessionController.new);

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
  final available =
      await ref.read(platformGatewayProvider).isBiometricAvailable();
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

final entryFilterProvider =
    NotifierProvider<FilterController, EntryFilter>(FilterController.new);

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
final weakPasswordDetectorProvider =
    Provider<WeakPasswordDetector>((ref) => const WeakPasswordDetector());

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

final themeModeProvider =
    NotifierProvider<ThemeModeController, ThemeMode>(ThemeModeController.new);
