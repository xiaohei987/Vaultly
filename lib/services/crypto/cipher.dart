import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

/// AES-256-GCM 对称加密封装（ADR 0004 决策二）。
///
/// nonce：每文件 / 每记录随机 96-bit（GCM 规范要求同一密钥下不复用）。
class CipherService {
  static const int nonceLength = 12;

  final AesGcm _algo = AesGcm.with256bits();
  final Random _random = Random.secure();

  /// 加密并返回 [EncryptedBox]（cipherText + nonce + mac）。
  Future<EncryptedBox> encrypt(List<int> plain, List<int> key) async {
    final nonce = Uint8List(nonceLength);
    for (var i = 0; i < nonceLength; i++) {
      nonce[i] = _random.nextInt(256);
    }
    final box = await _algo.encrypt(
      plain,
      secretKey: SecretKeyData(Uint8List.fromList(key)),
      nonce: nonce,
    );
    return EncryptedBox(
      cipherText: box.cipherText,
      nonce: box.nonce,
      mac: box.mac.bytes,
    );
  }

  /// 解密；校验失败（密钥错误 / 数据损坏）抛 [CipherException]。
  Future<Uint8List> decrypt(EncryptedBox box, List<int> key) async {
    try {
      final plain = await _algo.decrypt(
        SecretBox(
          box.cipherText,
          nonce: box.nonce,
          mac: Mac(box.mac),
        ),
        secretKey: SecretKeyData(Uint8List.fromList(key)),
      );
      return Uint8List.fromList(plain);
    } on Object {
      throw const CipherException('解密失败：密钥错误或数据已损坏');
    }
  }
}

/// 加密结果的不可变结构。
class EncryptedBox {
  const EncryptedBox({
    required this.cipherText,
    required this.nonce,
    required this.mac,
  });

  final List<int> cipherText;
  final List<int> nonce;
  final List<int> mac;

  Map<String, Object?> toJson() => {
        'c': cipherText,
        'n': nonce,
        'm': mac,
      };

  static EncryptedBox fromJson(Map<String, Object?> json) => EncryptedBox(
        cipherText: (json['c']! as List).cast<int>(),
        nonce: (json['n']! as List).cast<int>(),
        mac: (json['m']! as List).cast<int>(),
      );
}

class CipherException implements Exception {
  const CipherException(this.message);
  final String message;

  @override
  String toString() => message;
}
