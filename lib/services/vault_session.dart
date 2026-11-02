import 'dart:io';
import 'dart:typed_data';

import 'crypto/cipher.dart';
import 'crypto/key_wrapper.dart';
import 'platform/platform_channels.dart';
import 'settings_service.dart';
import 'vault_repository.dart';
import 'vault_store.dart';

/// 库会话编排：创建库 / 双通道解锁 / 换主密码 / 开关生物识别 / 锁定。
///
/// DEK 仅持有于内存（ADR 0004）；锁定即清内存并关闭存储层。
/// 生物识别遵循 ADR 0005：先经系统认证，再读取 RK 解包 DEK；
/// 主密码始终保留为降级解锁方式。
class VaultSession {
  VaultSession({
    required this.appDir,
    KeyWrapper? keyWrapper,
    required this.platform,
    required this.settings,
    VaultRepositoryFactory? repositoryFactory,
  })  : _keyWrapper = keyWrapper ?? KeyWrapper(),
        _repositoryFactory = repositoryFactory ?? _defaultRepository {
    _metaFile = File('$appDir${Platform.pathSeparator}vault.meta.json');
    _vaultFile = File('$appDir${Platform.pathSeparator}vault.vly');
  }

  static VaultRepository _defaultRepository(VaultStore store) {
    return VaultRepository(store: store, passwordHistoryLimit: 10);
  }

  final String appDir;
  final KeyWrapper _keyWrapper;
  final PlatformGateway platform;
  final SettingsService settings;
  final VaultRepositoryFactory _repositoryFactory;

  late final File _metaFile;
  late final File _vaultFile;

  VaultMeta? _meta;
  VaultRepository? _repository;

  VaultMeta? get meta => _meta;
  VaultRepository? get repository => _repository;
  bool get hasVault => _metaFile.existsSync();
  bool get isUnlocked => _repository?.isUnlocked ?? false;

  /// 创建新库（首次使用）：生成 DEK、写包装记录、初始化加密库文件。
  Future<void> createVault(String masterPassword) async {
    if (!appDir.isNotEmpty) {
      throw StateError('应用数据目录未就绪');
    }
    final meta = await _keyWrapper.createVaultMeta(masterPassword);
    final store = VaultStore(file: _vaultFile);
    final dek = await _keyWrapper.unwrapWithPassword(meta, masterPassword);
    await store.load(dek);
    meta.saveToFile(_metaFile);
    _meta = meta;
    _repository = _repositoryFactory(store);
    _repository!.dek = Uint8List.fromList(dek);
    // features/0006：建库即完成首次主密码验证，起算 72 小时保活窗口。
    await settings.markMasterPasswordVerified();
    // features/0006：设备具备可用生物识别时建库即默认启用（opt-out 优先）。
    await _autoEnableBiometricsIfEligible();
  }

  /// 预加载库元数据（不解锁）：使锁定页首帧即可判定生物识别是否可用
  /// （features/0006 双通道解锁前置）。库不存在或元数据损坏时静默忽略，
  /// 后续解锁尝试仍会显式报错。
  void ensureMetaLoaded() {
    if (_meta != null) {
      return;
    }
    try {
      _meta = VaultMeta.loadFromFile(_metaFile);
    } on Object catch (_) {
      _meta = null;
    }
  }

  /// 主密码解锁。错误抛 [WrongMasterPasswordException]。
  Future<void> unlockWithPassword(String password) async {
    final meta = _loadMeta();
    final dek = await _keyWrapper.unwrapWithPassword(meta, password);
    await _openWithDek(meta, dek);
    // features/0006：主密码验证成功重置保活计时。
    await settings.markMasterPasswordVerified();
    // features/0006：存量库在主密码解锁成功后自动补启（opt-out 优先）。
    await _autoEnableBiometricsIfEligible();
  }

  /// 生物识别解锁：认证 → 读 RK → 解包 DEK（ADR 0005）。
  /// 主密码保活窗口已超期时拒绝（features/0006），先走主密码通道。
  Future<void> unlockWithBiometrics() async {
    final meta = _loadMeta();
    if (settings.masterPasswordKeepAliveExpired) {
      throw const KeyWrapException('为防止忘记主密码，请先输入主密码解锁一次');
    }
    if (!meta.biometricEnabled) {
      throw const KeyWrapException('生物识别未开启');
    }
    final authenticated = await platform.authenticate(reason: '解锁 Vaultly 账号库');
    if (!authenticated) {
      throw const KeyWrapException('生物识别未通过');
    }
    final rk = await platform.secureRead(PlatformGatewayKeys.rkKey);
    if (rk == null) {
      throw const KeyWrapException('生物识别密钥不可用，请使用主密码解锁');
    }
    try {
      final dek = await _keyWrapper.unwrapWithRk(meta, rk);
      await _openWithDek(meta, dek);
    } on CipherException {
      throw const KeyWrapException('生物识别密钥校验失败，请使用主密码解锁');
    }
  }

  Future<void> _openWithDek(VaultMeta meta, List<int> dek) async {
    // 旧仓库实例（若存在）随流控制器一并释放，避免悬空订阅。
    await _repository?.dispose();
    final store = VaultStore(file: _vaultFile);
    await store.load(dek);
    _meta = meta;
    _repository = _repositoryFactory(store);
    _repository!.dek = Uint8List.fromList(dek);
  }

  /// 校验主密码是否正确：仅做 KDF 解包验证，不解锁、不重建仓库
  /// （导出确认等场景使用，避免干扰已订阅的仓库流，features/0002）。
  Future<bool> verifyMasterPassword(String password) async {
    final meta = _loadMeta();
    try {
      await _keyWrapper.unwrapWithPassword(meta, password);
      return true;
    } on KeyWrapException {
      return false;
    }
  }

  /// 首次使用时从加密备份建库（features/0002 恢复入口）：以备份的主密码
  /// 创建新库，再整库写入快照内容。快照解密校验由调用方先行完成。
  Future<void> createVaultFromBackup(
    VaultState replacement,
    String masterPassword,
  ) async {
    await createVault(masterPassword);
    final repo = _repository;
    if (repo == null || !repo.isUnlocked) {
      throw StateError('库未就绪');
    }
    await repo.replaceAll(replacement);
  }

  /// 锁定：清内存密钥与明文状态。
  void lock() {
    _repository?.lock();
  }

  /// 开启生物识别：生成 RK → 平台安全存储 → 追加 RK 包装记录。
  /// 手动开启视为解除显式关闭状态（features/0006 opt-out）。
  Future<void> enableBiometrics() async {
    final repo = _repository;
    final meta = _meta;
    if (repo == null || meta == null || !repo.isUnlocked) {
      throw StateError('需先解锁');
    }
    final dek = repo.dek;
    if (dek == null) {
      throw StateError('DEK 不可用');
    }
    final (newMeta, rk) = await _keyWrapper.enableBiometric(meta, dek);
    await platform.secureWrite(PlatformGatewayKeys.rkKey, rk);
    newMeta.saveToFile(_metaFile);
    _meta = newMeta;
    settings.biometricEnabled = true;
    settings.biometricOptOut = false;
    await settings.save();
  }

  /// 关闭生物识别：删除 RK 及其包装记录（ADR 0004/0005）。
  /// 同时记录显式关闭状态，此后不再随可用性检测自动重开（features/0006）。
  Future<void> disableBiometrics() async {
    final meta = _meta;
    if (meta == null) {
      throw StateError('库未就绪');
    }
    final newMeta = _keyWrapper.disableBiometric(meta);
    await platform.secureDelete(PlatformGatewayKeys.rkKey);
    newMeta.saveToFile(_metaFile);
    _meta = newMeta;
    settings.biometricEnabled = false;
    settings.biometricOptOut = true;
    await settings.save();
  }

  /// 换主密码：新盐重派生 KEK1 并重包装 DEK，不动库数据（ADR 0004）。
  Future<void> changeMasterPassword(String newPassword) async {
    final repo = _repository;
    final meta = _meta;
    if (repo == null || meta == null || !repo.isUnlocked) {
      throw StateError('需先解锁');
    }
    final dek = repo.dek;
    if (dek == null) {
      throw StateError('DEK 不可用');
    }
    final newMeta = await _keyWrapper.changeMasterPassword(meta, dek, newPassword);
    newMeta.saveToFile(_metaFile);
    _meta = newMeta;
    // features/0006：换主密码视作一次主密码验证成功，重置保活计时。
    await settings.markMasterPasswordVerified();
  }

  /// 按需自动启用生物识别（features/0006）：库未启用、用户未显式关闭、
  /// 设备具备可用生物识别三者同时满足才启用。任何失败静默忽略——
  /// 生物识别属便捷通道，不阻塞建库 / 解锁主流程。
  Future<void> _autoEnableBiometricsIfEligible() async {
    final meta = _meta;
    if (meta == null || meta.biometricEnabled || settings.biometricOptOut) {
      return;
    }
    if (!await platform.isBiometricAvailable()) {
      return;
    }
    try {
      await enableBiometrics();
    } on Object catch (_) {
      // 自动启用失败不影响主流程，用户仍可在设置页手动开启。
    }
  }

  VaultMeta _loadMeta() {
    final meta = VaultMeta.loadFromFile(_metaFile);
    if (meta == null) {
      throw const KeyWrapException('账号库不存在');
    }
    _meta = meta;
    return meta;
  }

  /// 主密码强度约束（ADR 0006：UI 约束而非加密依赖）：最短 8 位。
  static String? validateMasterPassword(String password) {
    if (password.length < 8) {
      return '主密码至少 8 位';
    }
    return null;
  }
}

typedef VaultRepositoryFactory = VaultRepository Function(VaultStore store);

/// 平台安全存储键名。
class PlatformGatewayKeys {
  static const String rkKey = 'vaultly.rk';
}

/// 生成条目图标预设色（按分类自动预设，features/0001 图标/颜色）。
class EntryPalette {
  static const List<String> colors = [
    '#4C8DFF', '#34C759', '#FF9500', '#AF52DE', '#FF2D55',
    '#5AC8FA', '#FFCC00', '#FF6B22', '#00C7BE', '#8E8E93',
  ];

  static String colorFor(String seed) {
    if (seed.isEmpty) {
      return colors.first;
    }
    var hash = 0;
    for (final rune in seed.runes) {
      hash = (hash * 31 + rune) & 0x7fffffff;
    }
    return colors[hash % colors.length];
  }
}
