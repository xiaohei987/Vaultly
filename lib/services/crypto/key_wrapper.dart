import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'cipher.dart';
import 'kdf.dart';

/// DEK 双包装密钥保管（ADR 0004 决策三）。
///
/// 结构：
/// 1. 首次创建库时生成随机 256-bit DEK；
/// 2. KEK1 = Argon2id(主密码, 随机盐)，DEK 被 KEK1 包装为一条包装记录；
/// 3. 开启生物识别时生成随机 256-bit RK 存入 Keychain/Keystore，
///    DEK 另被 RK 包装一条记录；关闭即删除该记录与 RK。
///
/// 包装记录含盐、参数与版本号，持久化为 vault 元数据侧车文件（JSON）。
/// 侧车文件本身不加密：其保密性由主密码强度 + Argon2id 保证
/// （与 KeePass / Bitwarden 本地库同构）。
class KeyWrapper {
  KeyWrapper({CipherService? cipher, this.kdf = const KdfService()})
      : _cipher = cipher ?? CipherService();

  static const int metaVersion = 1;
  static const int dekLength = 32;

  final CipherService _cipher;
  final KdfService kdf;
  final Random _random = Random.secure();

  /// 创建新的库密钥：生成 DEK 并以主密码包装，返回可持久化的元数据。
  Future<VaultMeta> createVaultMeta(String masterPassword) async {
    final dek = _randomBytes(dekLength);
    final wrap = await _wrapWithPassword(dek, masterPassword, kdf.params);
    return VaultMeta(
      version: metaVersion,
      kdf: kdf.params,
      wraps: [wrap],
      createdAt: DateTime.now().millisecondsSinceEpoch,
    );
  }

  /// 用主密码解出 DEK。主密码错误抛 [WrongMasterPasswordException]。
  Future<Uint8List> unwrapWithPassword(VaultMeta meta, String password) async {
    final wrap = meta.wrapOfKind(KeyWrapKind.password);
    if (wrap == null) {
      throw const WrongMasterPasswordException('主密码包装记录缺失');
    }
    final kek = await _deriveKek(password, wrap.salt, meta.kdf);
    return _unwrapDek(wrap, kek, '主密码错误');
  }

  /// 从主密码派生 KEK1（两段式 TOTP 门禁公开入口，ADR 0014）。
  Future<Uint8List> deriveKek(
    String password,
    List<int> salt,
    KdfParams params,
  ) {
    return _deriveKek(password, salt, params);
  }

  /// 以既有 KEK1 解出 DEK（两段式 TOTP 门禁：主密码验证与 DEK 解包分离，
  /// TOTP 通过后沿用已派生的 KEK，避免二次 Argon2id，ADR 0014）。
  Future<Uint8List> unwrapDekWithKek(VaultMeta meta, List<int> kek) async {
    final wrap = meta.wrapOfKind(KeyWrapKind.password);
    if (wrap == null) {
      throw const WrongMasterPasswordException('主密码包装记录缺失');
    }
    return _unwrapDek(wrap, kek, '主密码错误');
  }

  /// 用生物识别 RK 解出 DEK。认证失败 / 数据损坏抛 [KeyWrapException]。
  /// （[unwrapWithRkOfKind] 的 biometric 便捷形态。）
  Future<Uint8List> unwrapWithRk(VaultMeta meta, List<int> rk) async {
    return unwrapWithRkOfKind(meta, rk, KeyWrapKind.biometric);
  }

  /// 生成随机 RK 并写入 DEK 的生物识别包装记录（DEK 由调用方传入，仅在内存）。
  /// 已存在生物识别包装记录时做替换（幂等启用）：重复启用不留多条记录，
  /// 避免解锁时取到与安全存储中 RK 不对应的旧记录（features/0006）。
  Future<(VaultMeta, Uint8List)> enableBiometric(
    VaultMeta meta,
    List<int> dek,
  ) async {
    final rk = _randomBytes(dekLength);
    final box = await _cipher.encrypt(dek, rk);
    final wrap = KeyWrap(
      kind: KeyWrapKind.biometric,
      salt: const [],
      nonce: box.nonce,
      wrapped: box.cipherText,
      mac: box.mac,
      kdfParams: null,
    );
    final hasExisting = meta.wrapOfKind(KeyWrapKind.biometric) != null;
    final next = hasExisting
        ? meta.replaceWrap(KeyWrapKind.biometric, wrap)
        : meta.withWrap(wrap);
    return (next, rk);
  }

  /// 关闭生物识别：移除 RK 包装记录。
  VaultMeta disableBiometric(VaultMeta meta) {
    return meta.removeWrap(KeyWrapKind.biometric);
  }

  /// 用 [kind] 通道的 RK 解出 DEK（biometric / device 通用，
  /// ADR 0014 device 通道构造与 biometric 对等）。
  /// 认证失败 / 数据损坏抛 [KeyWrapException]。
  Future<Uint8List> unwrapWithRkOfKind(
    VaultMeta meta,
    List<int> rk,
    KeyWrapKind kind,
  ) async {
    final wrap = meta.wrapOfKind(kind);
    if (wrap == null) {
      throw const KeyWrapException('包装记录缺失');
    }
    return _unwrapDek(wrap, Uint8List.fromList(rk), '解锁密钥无效');
  }

  /// —— 登录二次验证（ADR 0014 决策一）——

  /// 绑定登录 TOTP：以 KEK1（Argon2id(主密码, password wrap 盐)）包裹
  /// secret 后写入 meta。盐与 password wrap 同值——解锁时单次 KDF 派生
  /// 同时服务 TOTP secret 与 DEK 两路解包裹（interfaces/0003）。
  Future<VaultMeta> bindLoginTotp(
    VaultMeta meta,
    List<int> secretBytes,
    String masterPassword,
  ) async {
    final passwordWrap = meta.wrapOfKind(KeyWrapKind.password);
    if (passwordWrap == null) {
      throw const KeyWrapException('主密码包装记录缺失');
    }
    final kek = await _deriveKek(masterPassword, passwordWrap.salt, meta.kdf);
    final box = await _cipher.encrypt(secretBytes, kek);
    return meta.copyWith(
      loginTotp: LoginTotpWrap(
        salt: passwordWrap.salt,
        nonce: box.nonce,
        wrapped: box.cipherText,
        mac: box.mac,
        kdfParams: meta.kdf,
      ),
    );
  }

  /// 用 KEK1 解出登录 TOTP secret。主密码错误（GCM 校验失败）抛
  /// [WrongMasterPasswordException]，门禁阶段不会让错误密码走到 TOTP。
  Future<Uint8List> unwrapLoginTotp(VaultMeta meta, List<int> kek) async {
    final wrap = meta.loginTotp;
    if (wrap == null) {
      throw const KeyWrapException('登录二次验证未绑定');
    }
    try {
      return await _cipher.decrypt(
        EncryptedBox(
          cipherText: wrap.wrapped,
          nonce: wrap.nonce,
          mac: wrap.mac,
        ),
        kek,
      );
    } on CipherException {
      throw const WrongMasterPasswordException('主密码错误');
    }
  }

  /// 移除登录 TOTP 绑定记录。
  VaultMeta unbindLoginTotp(VaultMeta meta) {
    return meta.copyWith(clearLoginTotp: true);
  }

  /// —— 可信设备扫码解锁（ADR 0014 决策二）——

  /// 配对：生成随机 RK 并写入 DEK 的 device 包装记录（RK 由手机保管，
  /// 桌面只留包装记录），同时落可信设备标识。幂等替换既有 device 包装
  /// （重复配对不留多条记录，与 enableBiometric 同语义）。
  Future<(VaultMeta, Uint8List)> enableTrustedDevice(
    VaultMeta meta,
    List<int> dek, {
    required String deviceId,
  }) async {
    final rk = _randomBytes(dekLength);
    final box = await _cipher.encrypt(dek, rk);
    final wrap = KeyWrap(
      kind: KeyWrapKind.device,
      salt: const [],
      nonce: box.nonce,
      wrapped: box.cipherText,
      mac: box.mac,
      kdfParams: null,
    );
    final hasExisting = meta.wrapOfKind(KeyWrapKind.device) != null;
    final next = (hasExisting
            ? meta.replaceWrap(KeyWrapKind.device, wrap)
            : meta.withWrap(wrap))
        .copyWith(trustedDeviceId: deviceId);
    return (next, rk);
  }

  /// 解绑可信设备：移除 device 包装与设备标识。
  VaultMeta disableTrustedDevice(VaultMeta meta) {
    return meta
        .removeWrap(KeyWrapKind.device)
        .copyWith(clearTrustedDeviceId: true);
  }

  /// 换主密码：新盐重派生 KEK1 并重包装 DEK（不动库数据，ADR 0004 影响）。
  /// [loginTotpSecret] 非空时（已绑定登录二次验证，ADR 0014）以新 KEK1
  /// 同步重加密 loginTotp 字段（其盐与新 password wrap 盐同值）。
  Future<VaultMeta> changeMasterPassword(
    VaultMeta meta,
    List<int> dek,
    String newPassword, {
    List<int>? loginTotpSecret,
  }) async {
    final wrap = await _wrapWithPassword(dek, newPassword, meta.kdf);
    var next = meta.replaceWrap(KeyWrapKind.password, wrap);
    if (loginTotpSecret != null) {
      // 新 KEK1 与新 DEK 包装同盐同派生（loginTotp 盐随 password wrap 盐）。
      final kek = await _deriveKek(newPassword, wrap.salt, meta.kdf);
      final box = await _cipher.encrypt(loginTotpSecret, kek);
      next = next.copyWith(
        loginTotp: LoginTotpWrap(
          salt: wrap.salt,
          nonce: box.nonce,
          wrapped: box.cipherText,
          mac: box.mac,
          kdfParams: meta.kdf,
        ),
      );
    }
    return next;
  }

  Future<KeyWrap> _wrapWithPassword(
    List<int> dek,
    String password,
    KdfParams params,
  ) async {
    final salt = _randomBytes(KdfService.saltLength);
    final kek = await _deriveKek(password, salt, params);
    final box = await _cipher.encrypt(dek, kek);
    return KeyWrap(
      kind: KeyWrapKind.password,
      salt: salt,
      nonce: box.nonce,
      wrapped: box.cipherText,
      mac: box.mac,
      kdfParams: params,
    );
  }

  Future<Uint8List> _deriveKek(String password, List<int> salt, KdfParams p) {
    return KdfService(
      memoryKiB: p.memoryKiB,
      iterations: p.iterations,
      parallelism: p.parallelism,
    ).deriveKey(password, salt);
  }

  Future<Uint8List> _unwrapDek(
    KeyWrap wrap,
    List<int> kek,
    String wrongMessage,
  ) async {
    try {
      return await _cipher.decrypt(
        EncryptedBox(
          cipherText: wrap.wrapped,
          nonce: wrap.nonce,
          mac: wrap.mac,
        ),
        kek,
      );
    } on CipherException {
      throw WrongMasterPasswordException(wrongMessage);
    }
  }

  Uint8List _randomBytes(int length) {
    final bytes = Uint8List(length);
    for (var i = 0; i < length; i++) {
      bytes[i] = _random.nextInt(256);
    }
    return bytes;
  }
}

/// 包装记录类别。
///
/// `device` 为可信设备扫码解锁的第三路包装（ADR 0014）：构造与 biometric
/// 对等（RK 直接作 KEK、盐为空），RK 由手机端保管、桌面不落盘。
enum KeyWrapKind { password, biometric, device }

/// 一条 DEK 包装记录（含盐、参数与版本号，见 ADR 0004）。
class KeyWrap {
  const KeyWrap({
    required this.kind,
    required this.salt,
    required this.nonce,
    required this.wrapped,
    required this.mac,
    required this.kdfParams,
  });

  final KeyWrapKind kind;
  final List<int> salt;
  final List<int> nonce;
  final List<int> wrapped;
  final List<int> mac;
  final KdfParams? kdfParams;

  Map<String, Object?> toJson() => {
        'kind': kind.name,
        'salt': salt,
        'nonce': nonce,
        'wrapped': wrapped,
        'mac': mac,
        'kdf': kdfParams?.toJson(),
      };

  static KeyWrap fromJson(Map<String, Object?> json) => KeyWrap(
        kind: _kindFromName(json['kind'] as String?),
        salt: (json['salt']! as List).cast<int>(),
        nonce: (json['nonce']! as List).cast<int>(),
        wrapped: (json['wrapped']! as List).cast<int>(),
        mac: (json['mac']! as List).cast<int>(),
        kdfParams: json['kdf'] == null
            ? null
            : KdfParams.fromJson(json['kdf']! as Map<String, Object?>),
      );

  /// 未知包装类型显式报错（ADR 0014 兼容性注意：旧实现回落 password 会把
  /// device 包装按主密码通道解析，静默错路不如显式报错——升级提示给出）。
  static KeyWrapKind _kindFromName(String? name) {
    for (final k in KeyWrapKind.values) {
      if (k.name == name) {
        return k;
      }
    }
    throw KeyWrapException('元数据包含未知包装类型「$name」，请升级应用');
  }
}

/// 登录二次验证包裹记录（ADR 0014 决策一）：库级 TOTP secret 以 KEK1
/// （Argon2id(主密码, password wrap 盐) 经 AES-256-GCM）包裹。盐与 password
/// wrap 保持同值（换主密码时同步更新），解锁门禁单次派生复用。
class LoginTotpWrap {
  const LoginTotpWrap({
    required this.salt,
    required this.nonce,
    required this.wrapped,
    required this.mac,
    required this.kdfParams,
  });

  final List<int> salt;
  final List<int> nonce;
  final List<int> wrapped;
  final List<int> mac;
  final KdfParams kdfParams;

  Map<String, Object?> toJson() => {
        'salt': salt,
        'nonce': nonce,
        'wrapped': wrapped,
        'mac': mac,
        'kdf': kdfParams.toJson(),
      };

  static LoginTotpWrap fromJson(Map<String, Object?> json) => LoginTotpWrap(
        salt: (json['salt']! as List).cast<int>(),
        nonce: (json['nonce']! as List).cast<int>(),
        wrapped: (json['wrapped']! as List).cast<int>(),
        mac: (json['mac']! as List).cast<int>(),
        kdfParams:
            KdfParams.fromJson(json['kdf']! as Map<String, Object?>),
      );
}

/// vault 元数据侧车（包装记录入库载体）。
class VaultMeta {
  const VaultMeta({
    required this.version,
    required this.kdf,
    required this.wraps,
    required this.createdAt,
    this.loginTotp,
    this.trustedDeviceId,
  });

  final int version;
  final KdfParams kdf;
  final List<KeyWrap> wraps;
  final int createdAt;

  /// 登录二次验证包裹字段（ADR 0014）：库级 TOTP secret 以 KEK1 包裹
  /// （盐与 password wrap 保持同值，解锁单次派生复用，见 interfaces/0003）。
  /// 非 null 即「已绑定」。
  final LoginTotpWrap? loginTotp;

  /// 可信设备标识（非敏感随机 ID，ADR 0014）：手机端据此索引保管的 RK。
  /// 非 null 即「已配对」。
  final String? trustedDeviceId;

  KeyWrap? wrapOfKind(KeyWrapKind kind) {
    for (final w in wraps) {
      if (w.kind == kind) {
        return w;
      }
    }
    return null;
  }

  VaultMeta copyWith({
    List<KeyWrap>? wraps,
    LoginTotpWrap? loginTotp,
    bool clearLoginTotp = false,
    String? trustedDeviceId,
    bool clearTrustedDeviceId = false,
  }) {
    return VaultMeta(
      version: version,
      kdf: kdf,
      wraps: wraps ?? this.wraps,
      createdAt: createdAt,
      loginTotp: clearLoginTotp ? null : (loginTotp ?? this.loginTotp),
      trustedDeviceId:
          clearTrustedDeviceId ? null : (trustedDeviceId ?? this.trustedDeviceId),
    );
  }

  VaultMeta withWrap(KeyWrap wrap) => copyWith(wraps: [...wraps, wrap]);

  VaultMeta replaceWrap(KeyWrapKind kind, KeyWrap wrap) {
    return copyWith(wraps: wraps.map((w) => w.kind == kind ? wrap : w).toList());
  }

  VaultMeta removeWrap(KeyWrapKind kind) {
    return copyWith(wraps: wraps.where((w) => w.kind != kind).toList());
  }

  bool get biometricEnabled => wrapOfKind(KeyWrapKind.biometric) != null;

  /// 登录二次验证已绑定（ADR 0014）。
  bool get loginTotpEnabled => loginTotp != null;

  /// 可信设备已配对（存在 device 包装）。
  bool get trustedDeviceEnabled => wrapOfKind(KeyWrapKind.device) != null;

  Map<String, Object?> toJson() => {
        'version': version,
        'kdf': kdf.toJson(),
        'wraps': wraps.map((w) => w.toJson()).toList(),
        'createdAt': createdAt,
        if (loginTotp != null) 'loginTotp': loginTotp!.toJson(),
        if (trustedDeviceId != null) 'trustedDeviceId': trustedDeviceId,
      };

  String encode() => jsonEncode(toJson());

  static VaultMeta fromJson(Map<String, Object?> json) => VaultMeta(
        version: json['version']! as int,
        kdf: KdfParams.fromJson(json['kdf']! as Map<String, Object?>),
        wraps: ((json['wraps'] ?? const []) as List)
            .map((e) => KeyWrap.fromJson(e as Map<String, Object?>))
            .toList(),
        createdAt: (json['createdAt'] ?? 0) as int,
        loginTotp: json['loginTotp'] == null
            ? null
            : LoginTotpWrap.fromJson(json['loginTotp']! as Map<String, Object?>),
        trustedDeviceId: json['trustedDeviceId'] as String?,
      );

  /// 读取侧车文件；不存在返回 null，格式错误抛 [KeyWrapException]。
  static VaultMeta? loadFromFile(File file) {
    if (!file.existsSync()) {
      return null;
    }
    try {
      final decoded = jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
      return VaultMeta.fromJson(decoded);
    } on Object {
      throw const KeyWrapException('库元数据已损坏');
    }
  }

  void saveToFile(File file) {
    final tmp = File('${file.path}.tmp');
    tmp.writeAsStringSync(encode(), flush: true);
    tmp.renameSync(file.path);
  }
}

class KeyWrapException implements Exception {
  const KeyWrapException(this.message);
  final String message;

  @override
  String toString() => message;
}

class WrongMasterPasswordException extends KeyWrapException {
  const WrongMasterPasswordException(super.message);
}
