import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import '../core/base32.dart';
import 'crypto/cipher.dart';
import 'crypto/key_wrapper.dart';
import 'platform/platform_channels.dart';
import 'settings_service.dart';
import 'totp.dart';
import 'totp_gate.dart';
import 'trusted_device/trusted_device_listener.dart';
import 'trusted_device/trusted_device_protocol.dart';
import 'vault_repository.dart';
import 'vault_store.dart';

/// 库会话编排：创建库 / 三通道解锁（主密码 + TOTP 门禁 / 生物识别 /
/// 可信设备扫码）/ 换主密码 / 开关生物识别 / 配对与解绑可信设备 / 锁定。
///
/// DEK 仅持有于内存（ADR 0004）；锁定即清内存并关闭存储层。
/// 生物识别遵循 ADR 0005：先经系统认证，再读取 RK 解包 DEK；
/// 主密码始终保留为降级解锁方式。
/// 登录二次验证与可信设备扫码解锁见 ADR 0014：TOTP 门禁仅作用于主密码
/// 通道；扫码解锁免主密码免 2FA，但同受 72 小时主密码保活约束。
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

  /// 登录二次验证门禁的待完成解锁（主密码已验证、TOTP 未验证的中间态，
  /// features/0008 两段式流程）；锁定 / 换密码 / 完成解锁即清。
  _PendingTotpUnlock? _pendingTotpUnlock;

  /// 登录二次验证连续失败退避（内存态，ADR 0014）。
  final TotpGate _totpGate = TotpGate();

  /// 进行中的可信设备会话（配对 / 扫码解锁监听器），锁定时一并关闭。
  final List<TrustedDeviceListener> _activeDeviceSessions = [];

  VaultMeta? get meta => _meta;
  VaultRepository? get repository => _repository;
  bool get hasVault => _metaFile.existsSync();
  bool get isUnlocked => _repository?.isUnlocked ?? false;

  /// 登录二次验证已绑定（锁定页据此预知需展示 TOTP 输入）。
  bool get loginTotpEnabled => _meta?.loginTotpEnabled ?? false;

  /// 可信设备已配对（锁定页据此展示扫码解锁入口）。
  bool get trustedDeviceEnabled => _meta?.trustedDeviceEnabled ?? false;

  /// 当前 TOTP 退避剩余毫秒数（0 = 无退避，供解锁页展示倒计时）。
  int get totpBackoffRemainingMs => _totpGate.backoffRemainingMs();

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
  ///
  /// 已绑定登录二次验证（ADR 0014）时为两段式：
  /// 1. 不带 [totpCode] 调用 → 校验主密码并解出 TOTP secret 后抛
  ///    [TotpRequiredException]（DEK 不解包，不进内存）；
  /// 2. UI 补充当前验证码再次调用 → 校验通过（±1 步长窗口、常数时间
  ///    比较、连续失败限次退避）才解包 DEK 进入。
  Future<void> unlockWithPassword(String password, {String? totpCode}) async {
    final meta = _loadMeta();
    final passwordWrap = meta.wrapOfKind(KeyWrapKind.password);
    if (passwordWrap == null) {
      throw const WrongMasterPasswordException('主密码包装记录缺失');
    }
    if (!meta.loginTotpEnabled) {
      final dek = await _keyWrapper.unwrapWithPassword(meta, password);
      await _openWithDek(meta, dek);
      // features/0006：主密码验证成功重置保活计时。
      await settings.markMasterPasswordVerified();
      // features/0006：存量库在主密码解锁成功后自动补启（opt-out 优先）。
      await _autoEnableBiometricsIfEligible();
      return;
    }
    // —— 已绑定：两段式门禁 ——
    var pending = _pendingTotpUnlock;
    if (pending == null ||
        pending.password != password ||
        pending.expired) {
      _clearPendingTotp();
      Uint8List kek;
      String secretBase32;
      try {
        kek = await _keyWrapper
            .deriveKek(password, passwordWrap.salt, meta.kdf);
        final secretBytes = await _keyWrapper.unwrapLoginTotp(meta, kek);
        secretBase32 = utf8.decode(secretBytes);
      } on WrongMasterPasswordException {
        // 主密码错误：丢弃任何待完成状态（错误密码不会走到 TOTP 环节）。
        _clearPendingTotp();
        rethrow;
      }
      pending = _PendingTotpUnlock(
        password: password,
        kek: kek,
        secretBase32: secretBase32,
      );
      _pendingTotpUnlock = pending;
    }
    if (totpCode == null || totpCode.trim().isEmpty) {
      throw const TotpRequiredException();
    }
    final backoffMs = _totpGate.backoffRemainingMs();
    if (backoffMs > 0) {
      throw TotpBackoffException(backoffMs);
    }
    if (!TotpService.verifyCode(
      secretBase32: pending.secretBase32,
      code: totpCode,
    )) {
      _totpGate.recordFailure();
      throw const TotpMismatchException();
    }
    _totpGate.recordSuccess();
    final dek = await _keyWrapper.unwrapDekWithKek(meta, pending.kek);
    _clearPendingTotp();
    await _openWithDek(meta, dek);
    await settings.markMasterPasswordVerified();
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
      final dek = await _keyWrapper.unwrapWithRkOfKind(
        meta,
        rk,
        KeyWrapKind.biometric,
      );
      await _openWithDek(meta, dek);
    } on CipherException {
      throw const KeyWrapException('生物识别密钥校验失败，请使用主密码解锁');
    }
  }

  /// 可信设备扫码解锁（ADR 0014 决策二）：起一次性局域网监听并返回
  /// 二维码句柄；手机扫码 + 本机认证 + 确认后回送保管 RK，桌面验证通过
  /// 直接进入（免主密码、免 2FA）。主密码保活超期时拒绝（先主密码一次）。
  /// 未配对抛 [KeyWrapException]。
  Future<TrustedDeviceInvitation> beginTrustedDeviceUnlock() async {
    final meta = _loadMeta();
    if (settings.masterPasswordKeepAliveExpired) {
      throw const KeyWrapException('为防止忘记主密码，请先输入主密码解锁一次');
    }
    final deviceWrap = meta.wrapOfKind(KeyWrapKind.device);
    final deviceId = meta.trustedDeviceId;
    if (deviceWrap == null || deviceId == null || deviceId.isEmpty) {
      throw const KeyWrapException('可信设备未配对');
    }
    final listener = TrustedDeviceListener(
      pairing: false,
      deviceId: deviceId,
      challenge: TrustedDeviceProtocol.newChallenge(),
      onHandshake: (request) async {
        final rkB64 = request.inner['rk'];
        if (rkB64 is! String) {
          return const HandshakeOutcome.reject();
        }
        List<int> rk;
        try {
          rk = base64Decode(rkB64);
        } on FormatException {
          return const HandshakeOutcome.reject();
        }
        try {
          // 挑战与设备标识已由监听器校验；RK 有效才解包 DEK 开库。
          final current = _loadMeta();
          final dek = await _keyWrapper.unwrapWithRkOfKind(
            current,
            rk,
            KeyWrapKind.device,
          );
          await _openWithDek(current, dek);
          return const HandshakeOutcome.accept({'ok': true});
        } on Object catch (_) {
          return const HandshakeOutcome.reject();
        }
      },
    );
    final invitation = await _startDeviceSession(listener);
    return invitation;
  }

  /// 发起可信设备配对（解锁态，ADR 0014）：生成随机 RK 与 device 包装
  /// （桌面只留包装记录，RK 经加密握手送入手机安全存储保管），起一次性
  /// 监听并返回二维码句柄。
  Future<TrustedDeviceInvitation> beginTrustedDevicePairing() async {
    final repo = _repository;
    final meta = _meta;
    if (repo == null || meta == null || !repo.isUnlocked) {
      throw StateError('需先解锁');
    }
    final dek = repo.dek;
    if (dek == null) {
      throw StateError('DEK 不可用');
    }
    final deviceId =
        meta.trustedDeviceId ?? TrustedDeviceProtocol.newDeviceId();
    final (newMeta, rk) = await _keyWrapper.enableTrustedDevice(
      meta,
      dek,
      deviceId: deviceId,
    );
    newMeta.saveToFile(_metaFile);
    _meta = newMeta;
    final listener = TrustedDeviceListener(
      pairing: true,
      deviceId: deviceId,
      challenge: TrustedDeviceProtocol.newChallenge(),
      onHandshake: (request) async {
        // 手机已通过本机认证 + 确认（回调前提），送出 RK（加密传输）。
        return HandshakeOutcome.accept({'rk': base64Encode(rk)});
      },
    );
    return _startDeviceSession(listener);
  }

  /// 解绑可信设备（解锁态）：删除 device 包装与设备标识。
  Future<void> unbindTrustedDevice() async {
    final meta = _meta;
    if (meta == null) {
      throw StateError('库未就绪');
    }
    final newMeta = _keyWrapper.disableTrustedDevice(meta);
    newMeta.saveToFile(_metaFile);
    _meta = newMeta;
  }

  Future<TrustedDeviceInvitation> _startDeviceSession(
    TrustedDeviceListener listener,
  ) async {
    final uri = await listener.start(await lanIpv4Address());
    _activeDeviceSessions.add(listener);
    unawaited(
      listener.done.whenComplete(() => _activeDeviceSessions.remove(listener)),
    );
    return TrustedDeviceInvitation(uri: uri, listener: listener);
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

  /// 锁定：清内存密钥与明文状态；两段式待完成状态与进行中的可信设备
  /// 会话一并终止。
  void lock() {
    _repository?.lock();
    _clearPendingTotp();
    _totpGate.reset();
    for (final listener in List<TrustedDeviceListener>.of(_activeDeviceSessions)) {
      unawaited(listener.cancel());
    }
    _activeDeviceSessions.clear();
  }

  /// —— 登录二次验证绑定管理（解锁态，ADR 0014）——

  /// 生成绑定用 TOTP 密钥与 otpauth:// URI（任意标准验证器可录入，
  /// 含 Vaultly 手机端把绑定码存为条目）。仅生成，未落盘；用户输入当前码
  /// 校验通过后由 [bindLoginTotp] 持久化。
  static String generateLoginTotpUri({String accountLabel = 'Vaultly'}) {
    final secret = Base32.encode(_randomSecretBytes());
    return 'otpauth://totp/$accountLabel?secret=$secret&issuer=Vaultly&algorithm=SHA1&digits=6&period=30';
  }

  static Uint8List _randomSecretBytes() {
    final bytes = Uint8List(20);
    final random = Random.secure();
    for (var i = 0; i < bytes.length; i++) {
      bytes[i] = random.nextInt(256);
    }
    return bytes;
  }

  /// 绑定登录二次验证：先以当前验证码校验 [secretBase32] 有效（用户
  /// 已在验证器录入），再以 KEK1（Argon2id(主密码, password wrap 盐)）
  /// 包裹后写入 meta 侧车。绑定后主密码通道需再输当前码（ADR 0014）。
  Future<void> bindLoginTotp({
    required String secretBase32,
    required String code,
    required String masterPassword,
  }) async {
    final meta = _meta;
    if (meta == null || !isUnlocked) {
      throw StateError('需先解锁');
    }
    final normalized = secretBase32.trim();
    if (!Base32.looksLikeBase32(normalized)) {
      throw const FormatException('TOTP 密钥格式无效');
    }
    // 当前码校验通过才落盘：确保绑定即刻可用，避免自锁。
    if (!TotpService.verifyCode(secretBase32: normalized, code: code)) {
      throw const TotpMismatchException();
    }
    final newMeta = await _keyWrapper.bindLoginTotp(
      meta,
      utf8.encode(normalized),
      masterPassword,
    );
    newMeta.saveToFile(_metaFile);
    _meta = newMeta;
    _totpGate.reset();
  }

  /// 解绑登录二次验证：需当前主密码（解出 secret）与当前验证码确认
  /// （ADR 0014：换绑 / 解绑须输入当前 TOTP 码）。
  Future<void> unbindLoginTotp({
    required String code,
    required String masterPassword,
  }) async {
    final meta = _meta;
    if (meta == null || !isUnlocked) {
      throw StateError('需先解锁');
    }
    final secretBase32 = await loginTotpSecretWithPassword(masterPassword);
    if (!TotpService.verifyCode(secretBase32: secretBase32, code: code)) {
      _totpGate.recordFailure();
      throw const TotpMismatchException();
    }
    _totpGate.recordSuccess();
    final newMeta = _keyWrapper.unbindLoginTotp(meta);
    newMeta.saveToFile(_metaFile);
    _meta = newMeta;
  }

  /// 以主密码解出登录 TOTP secret（绑定管理用；主密码错误抛
  /// [WrongMasterPasswordException]）。
  Future<String> loginTotpSecretWithPassword(String masterPassword) async {
    final meta = _loadMeta();
    final wrap = meta.wrapOfKind(KeyWrapKind.password);
    if (wrap == null || !meta.loginTotpEnabled) {
      throw const KeyWrapException('登录二次验证未绑定');
    }
    final kek = await _keyWrapper.deriveKek(masterPassword, wrap.salt, meta.kdf);
    return utf8.decode(await _keyWrapper.unwrapLoginTotp(meta, kek));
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
  /// 已绑定登录二次验证时（ADR 0014）须提供 [currentPassword]：
  /// 解出 TOTP secret 后以新 KEK1 同步重加密 loginTotp 字段（device
  /// 包装不受影响，其密钥是 RK 非 KEK1）。
  Future<void> changeMasterPassword(
    String newPassword, {
    String? currentPassword,
  }) async {
    final repo = _repository;
    final meta = _meta;
    if (repo == null || meta == null || !repo.isUnlocked) {
      throw StateError('需先解锁');
    }
    final dek = repo.dek;
    if (dek == null) {
      throw StateError('DEK 不可用');
    }
    Uint8List? totpSecretBytes;
    if (meta.loginTotpEnabled) {
      if (currentPassword == null || currentPassword.isEmpty) {
        throw const WrongMasterPasswordException('请输入当前主密码');
      }
      totpSecretBytes =
          utf8.encode(await loginTotpSecretWithPassword(currentPassword));
    }
    final newMeta = await _keyWrapper.changeMasterPassword(
      meta,
      dek,
      newPassword,
      loginTotpSecret: totpSecretBytes,
    );
    newMeta.saveToFile(_metaFile);
    _meta = newMeta;
    _clearPendingTotp();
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

  /// 丢弃两段式解锁的中间态（密钥材料仅内存，随手清引用）。
  void _clearPendingTotp() {
    _pendingTotpUnlock = null;
  }

  /// 主密码强度约束（ADR 0006：UI 约束而非加密依赖）：最短 8 位。
  static String? validateMasterPassword(String password) {
    if (password.length < 8) {
      return '主密码至少 8 位';
    }
    return null;
  }
}

/// 主密码已验证、TOTP 未验证的两段式中间态（ADR 0014）。
/// KEK 与 secret 仅内存持有，有效期 [ttl] 后作废（防挂起会话无限累积）。
class _PendingTotpUnlock {
  _PendingTotpUnlock({
    required this.password,
    required this.kek,
    required this.secretBase32,
  }) : createdAt = DateTime.now();

  static const Duration ttl = Duration(minutes: 5);

  /// 已验证的主密码（TOTP 阶段重入时校验一致性）。
  final String password;

  /// 主密码派生的 KEK1（TOTP 验证通过后用于解包 DEK）。
  final Uint8List kek;

  /// 已解出的 TOTP secret（Base32，内存态）。
  final String secretBase32;

  final DateTime createdAt;

  bool get expired =>
      DateTime.now().difference(createdAt) > ttl;
}

/// 扫码解锁 / 配对会话的对外句柄：UI 依据 [uri] 渲染二维码，会话结束
/// （成功 / 超时 / 取消）以 [listener.done] 通知。
class TrustedDeviceInvitation {
  const TrustedDeviceInvitation({required this.uri, required this.listener});

  /// 二维码内容（vaultly://device/pair|unlock URI）。
  final String uri;

  /// 一次性监听器（cancel / done）。
  final TrustedDeviceListener listener;
}

/// 主密码正确但需要 TOTP 第二因子（ADR 0014 两段式第一步）。
class TotpRequiredException extends KeyWrapException {
  const TotpRequiredException() : super('请输入验证器当前验证码');
}

/// TOTP 验证码不匹配。
class TotpMismatchException extends KeyWrapException {
  const TotpMismatchException() : super('验证码不正确');
}

/// TOTP 连续失败进入退避冷却。
class TotpBackoffException extends KeyWrapException {
  const TotpBackoffException(this.remainingMs) : super('尝试次数过多，请稍后再试');

  /// 剩余冷却毫秒数（UI 倒计时）。
  final int remainingMs;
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
