import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

/// 主密码 / 备份密钥派生（ADR 0004：Argon2id）。
///
/// 参数基线 m=64MiB / t=3 / p=1，写入包装记录与备份头，未来升级靠版本号迁移。
/// 实现采用 cryptography 包纯 Dart Argon2id（ADR 0004 允许的回退路径）。
class KdfService {
  const KdfService({this.memoryKiB = 65536, this.iterations = 3, this.parallelism = 1});

  static const int saltLength = 16;
  static const int keyLength = 32;

  final int memoryKiB;
  final int iterations;
  final int parallelism;

  KdfParams get params => KdfParams(
        memoryKiB: memoryKiB,
        iterations: iterations,
        parallelism: parallelism,
        hashLength: keyLength,
      );

  /// 从口令派生 256-bit 密钥。[salt] 必须为随机盐（首次生成 16 字节）。
  Future<Uint8List> deriveKey(String password, List<int> salt) async {
    final argon2 = Argon2id(
      memory: memoryKiB,
      parallelism: parallelism,
      iterations: iterations,
      hashLength: keyLength,
    );
    final key = await argon2.deriveKey(
      secretKey: SecretKeyData(utf8.encode(password)),
      nonce: salt,
    );
    final bytes = await key.extractBytes();
    return Uint8List.fromList(bytes);
  }

  Map<String, Object?> paramsToJson() => params.toJson();
}

/// Argon2id 参数（随包装记录 / 备份头持久化，供未来迁移）。
class KdfParams {
  const KdfParams({
    required this.memoryKiB,
    required this.iterations,
    required this.parallelism,
    required this.hashLength,
  });

  final int memoryKiB;
  final int iterations;
  final int parallelism;
  final int hashLength;

  Map<String, Object?> toJson() => {
        'algo': 'Argon2id',
        'm': memoryKiB,
        't': iterations,
        'p': parallelism,
        'hashLength': hashLength,
      };

  static KdfParams fromJson(Map<String, Object?> json) => KdfParams(
        memoryKiB: json['m']! as int,
        iterations: json['t']! as int,
        parallelism: json['p']! as int,
        hashLength: json['hashLength']! as int,
      );
}
