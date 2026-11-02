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

  /// 用生物识别 RK 解出 DEK。认证失败 / 数据损坏抛 [KeyWrapException]。
  Future<Uint8List> unwrapWithRk(VaultMeta meta, List<int> rk) async {
    final wrap = meta.wrapOfKind(KeyWrapKind.biometric);
    if (wrap == null) {
      throw const KeyWrapException('生物识别未开启');
    }
    return _unwrapDek(wrap, Uint8List.fromList(rk), '生物识别密钥无效');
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

  /// 换主密码：新盐重派生 KEK1 并重包装 DEK（不动库数据，ADR 0004 影响）。
  Future<VaultMeta> changeMasterPassword(
    VaultMeta meta,
    List<int> dek,
    String newPassword,
  ) async {
    final wrap = await _wrapWithPassword(dek, newPassword, meta.kdf);
    return meta.replaceWrap(KeyWrapKind.password, wrap);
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
enum KeyWrapKind { password, biometric }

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
        kind: KeyWrapKind.values.firstWhere(
          (k) => k.name == json['kind'],
          orElse: () => KeyWrapKind.password,
        ),
        salt: (json['salt']! as List).cast<int>(),
        nonce: (json['nonce']! as List).cast<int>(),
        wrapped: (json['wrapped']! as List).cast<int>(),
        mac: (json['mac']! as List).cast<int>(),
        kdfParams: json['kdf'] == null
            ? null
            : KdfParams.fromJson(json['kdf']! as Map<String, Object?>),
      );
}

/// vault 元数据侧车（包装记录入库载体）。
class VaultMeta {
  const VaultMeta({
    required this.version,
    required this.kdf,
    required this.wraps,
    required this.createdAt,
  });

  final int version;
  final KdfParams kdf;
  final List<KeyWrap> wraps;
  final int createdAt;

  KeyWrap? wrapOfKind(KeyWrapKind kind) {
    for (final w in wraps) {
      if (w.kind == kind) {
        return w;
      }
    }
    return null;
  }

  VaultMeta withWrap(KeyWrap wrap) =>
      VaultMeta(version: version, kdf: kdf, wraps: [...wraps, wrap], createdAt: createdAt);

  VaultMeta replaceWrap(KeyWrapKind kind, KeyWrap wrap) {
    final next = wraps.map((w) => w.kind == kind ? wrap : w).toList();
    return VaultMeta(version: version, kdf: kdf, wraps: next, createdAt: createdAt);
  }

  VaultMeta removeWrap(KeyWrapKind kind) {
    return VaultMeta(
      version: version,
      kdf: kdf,
      wraps: wraps.where((w) => w.kind != kind).toList(),
      createdAt: createdAt,
    );
  }

  bool get biometricEnabled => wrapOfKind(KeyWrapKind.biometric) != null;

  Map<String, Object?> toJson() => {
        'version': version,
        'kdf': kdf.toJson(),
        'wraps': wraps.map((w) => w.toJson()).toList(),
        'createdAt': createdAt,
      };

  String encode() => jsonEncode(toJson());

  static VaultMeta fromJson(Map<String, Object?> json) => VaultMeta(
        version: json['version']! as int,
        kdf: KdfParams.fromJson(json['kdf']! as Map<String, Object?>),
        wraps: ((json['wraps'] ?? const []) as List)
            .map((e) => KeyWrap.fromJson(e as Map<String, Object?>))
            .toList(),
        createdAt: (json['createdAt'] ?? 0) as int,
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
