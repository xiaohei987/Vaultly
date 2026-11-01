import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/entry_filter.dart';
import '../services/clipboard_service.dart';
import '../services/platform/platform_channels.dart';
import '../services/settings_service.dart';
import '../services/vault_repository.dart';
import '../services/vault_session.dart';

export '../models/entry_filter.dart';
export '../services/vault_repository.dart' show VaultRepository, VaultSnapshot;
export '../services/vault_session.dart' show EntryPalette, VaultSession;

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
  final dir = await ref.watch(appDirProvider);
  final service = SettingsService(
    file: File('$dir${Platform.pathSeparator}settings.json'),
  );
  await service.load();
  return service;
});

/// 库会话（依赖应用目录与设置）。
final vaultSessionProvider = FutureProvider<VaultSession>((ref) async {
  final dir = await ref.watch(appDirProvider);
  final settings = await ref.watch(settingsProvider);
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

  /// 生物识别解锁（ADR 0005：认证绑定 RK 解包，不可用自动回落主密码）。
  Future<bool> unlockWithBiometrics() async {
    final session = _session;
    if (session == null) {
      return false;
    }
    try {
      await session.unlockWithBiometrics();
      state = const SessionState(phase: AppPhase.unlocked);
      return true;
    } on Object catch (e) {
      state = SessionState(phase: AppPhase.locked, error: e.toString());
      return false;
    }
  }

  /// 锁定（手动 / 自动锁定计时触发）。
  void lock() {
    _session?.lock();
    ref.read(clipboardServiceProvider).clearNow();
    state = const SessionState(phase: AppPhase.locked);
  }

  VaultSession? get session => _session;
}

final sessionProvider =
    NotifierProvider<SessionController, SessionState>(SessionController.new);

/// 当前条目列表过滤条件。
class FilterController extends Notifier<EntryFilter> {
  @override
  EntryFilter build() => const EntryFilter();

  void update(EntryFilter filter) => state = filter;

  void clear() => state = const EntryFilter();
}

final entryFilterProvider =
    NotifierProvider<FilterController, EntryFilter>(FilterController.new);

/// 自动锁定分钟数（从设置读取；0 或缺省按默认值）。
final autoLockMinutesProvider = FutureProvider<int>((ref) async {
  final settings = await ref.watch(settingsProvider);
  return settings.autoLockMinutes;
});

/// 剪贴板自动清空秒数。
final clipboardSecondsProvider = FutureProvider<int>((ref) async {
  final settings = await ref.watch(settingsProvider);
  return settings.clipboardClearSeconds;
});
