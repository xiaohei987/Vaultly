import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:cryptography/cryptography.dart';
import 'package:vaultly/models/vault_models.dart';
import 'package:vaultly/services/crypto/cipher.dart';
import 'package:vaultly/services/crypto/kdf.dart';
import 'package:vaultly/services/crypto/key_wrapper.dart';
import 'package:vaultly/services/vault_store.dart';

/// 加密层验收：NIST GCM 向量、RFC 9106 Argon2id 向量、DEK 双包装与库文件加密。
void main() {
  group('AES-256-GCM（NIST GCM 规范测试向量）', () {
    final cipher = CipherService();

    Uint8List zeros(int n) => Uint8List(n);

    test('Test Case 13：空明文', () async {
      final box = await cipher.encrypt(const [], zeros(32) as List<int>);
      // 使用固定 nonce 与密钥复现规范向量。
      final algo = AesGcm.with256bits();
      final secretBox = await algo.encrypt(
        const [],
        secretKey: SecretKeyData(zeros(32)),
        nonce: zeros(12),
      );
      expect(
        secretBox.mac.bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join(),
        '530f8afbc74536b9a963b4f1c4cb738b',
      );
      // box 结构一致性。
      expect(box.cipherText, isEmpty);
      expect(box.mac, hasLength(16));
    });

    test('Test Case 14：16 字节零明文', () async {
      final algo = AesGcm.with256bits();
      final secretBox = await algo.encrypt(
        zeros(16),
        secretKey: SecretKeyData(zeros(32)),
        nonce: zeros(12),
      );
      expect(
        secretBox.cipherText
            .map((b) => b.toRadixString(16).padLeft(2, '0'))
            .join(),
        'cea7403d4d606b6e074ec5d3baf39d18',
      );
      expect(
        secretBox.mac.bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join(),
        'd0d1c8a799996bf0265b98b5d48ab919',
      );
    });

    test('加解密往返 + 篡改检测', () async {
      final key = Uint8List.fromList(
        List<int>.generate(32, (i) => i + 1),
      );
      final plain = utf8ToList('Vaultly 加密往返测试 ✓');
      final box = await cipher.encrypt(plain, key);
      final decrypted = await cipher.decrypt(box, key);
      expect(decrypted, plain);

      // 篡改密文后必须失败。
      final tampered = Uint8List.fromList(box.cipherText);
      tampered[0] ^= 0x01;
      expect(
        () => cipher.decrypt(
              EncryptedBox(
                cipherText: tampered,
                nonce: box.nonce,
                mac: box.mac,
              ),
              key,
            ),
        throwsA(isA<CipherException>()),
      );

      // 错误密钥必须失败。
      expect(
        () => cipher.decrypt(box, Uint8List.fromList(List<int>.filled(32, 0))),
        throwsA(isA<CipherException>()),
      );
    });
  });

  group('Argon2id（RFC 9106 测试向量 v1.3）', () {
    test('m=32, t=3, p=4, 32 字节标签', () async {
      final argon2 = Argon2id(
        memory: 32,
        iterations: 3,
        parallelism: 4,
        hashLength: 32,
      );
      final key = await argon2.deriveKey(
        secretKey: SecretKeyData(List<int>.filled(32, 0x01)),
        nonce: List<int>.filled(16, 0x02),
        optionalSecret: List<int>.filled(8, 0x03),
        associatedData: List<int>.filled(12, 0x04),
      );
      final bytes = await key.extractBytes();
      final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
      expect(
        hex,
        '0d640df58d78766c08c037a34a8b53c9d01ef0452d75b65eb52520e96b01e659',
      );
    });
  });

  group('DEK 双包装（ADR 0004）', () {
    // 测试用小参数（m=1024 KiB, t=1, p=1），生产基线为 m=64MiB/t=3/p=1。
    final kdf = KdfServiceSpec.memory1024;
    late KeyWrapper wrapper;

    setUp(() {
      wrapper = KeyWrapper(kdf: kdf);
    });

    test('创建 → 主密码解锁 → 换主密码 → 旧密码失败新密码成功', () async {
      var meta = await wrapper.createVaultMeta('correct horse battery');
      final dek = await wrapper.unwrapWithPassword(meta, 'correct horse battery');
      expect(dek, hasLength(32));

      meta = await wrapper.changeMasterPassword(meta, dek, 'new password 123');
      final dek2 = await wrapper.unwrapWithPassword(meta, 'new password 123');
      expect(dek2, dek);

      expect(
        () => wrapper.unwrapWithPassword(meta, 'correct horse battery'),
        throwsA(isA<WrongMasterPasswordException>()),
      );
    });

    test('生物识别开关：包装记录增删', () async {
      var meta = await wrapper.createVaultMeta('p@ssw0rd-9');
      final dek = await wrapper.unwrapWithPassword(meta, 'p@ssw0rd-9');
      expect(meta.biometricEnabled, isFalse);

      final (meta2, rk) = await wrapper.enableBiometric(meta, dek);
      expect(meta2.biometricEnabled, isTrue);
      expect(rk, hasLength(32));
      final dekViaRk = await wrapper.unwrapWithRk(meta2, rk);
      expect(dekViaRk, dek);

      final meta3 = wrapper.disableBiometric(meta2);
      expect(meta3.biometricEnabled, isFalse);
      expect(
        () => wrapper.unwrapWithRk(meta3, rk),
        throwsA(isA<KeyWrapException>()),
      );
      // 主密码通道不受影响。
      expect(await wrapper.unwrapWithPassword(meta3, 'p@ssw0rd-9'), dek);
    });

    test('meta 序列化往返', () async {
      final meta = await wrapper.createVaultMeta('roundtrip pwd');
      final restored = VaultMeta.fromJson(
        (await Future.value(meta.toJson()))
            .cast<String, Object?>(),
      );
      final dek = await wrapper.unwrapWithPassword(restored, 'roundtrip pwd');
      expect(dek, hasLength(32));
      expect(
        () => wrapper.unwrapWithPassword(restored, 'wrong pwd'),
        throwsA(isA<WrongMasterPasswordException>()),
      );
    });
  });

  group('VaultStore 加密库文件（验收：文件不可读出明文）', () {
    late Directory tmp;

    setUp(() => tmp = Directory.systemTemp.createTempSync('vaultly_test'));
    tearDown(() => tmp.deleteSync(recursive: true));

    test('保存后文件为密文，重新加载一致', () async {
      final file = File('${tmp.path}${Platform.pathSeparator}vault.vly');
      final store = VaultStore(file: file);
      final dek = Uint8List.fromList(List<int>.generate(32, (i) => i * 3 + 1));
      await store.load(dek);
      final state = store.state;
      state.entries.add(_makeEntry('站点A'));
      await store.flush(dek);

      final bytes = file.readAsBytesSync();
      final asText = String.fromCharCodes(bytes);
      expect(asText.contains('站点A'), isFalse, reason: '文件不应包含明文条目');
      expect(asText.contains('user-a'), isFalse, reason: '文件不应包含明文账号');
      expect(bytes.sublist(0, 4), [0x56, 0x4C, 0x59, 0x31], reason: 'magic VLY1');

      // 重新加载（模拟重启）。
      final store2 = VaultStore(file: file);
      await store2.load(dek);
      expect(store2.state.entries.single.name, '站点A');

      // 错误 DEK 解密失败。
      final store3 = VaultStore(file: file);
      expect(
        () => store3.load(Uint8List.fromList(List<int>.filled(32, 9))),
        throwsA(isA<CipherException>()),
      );
    });
  });
}

List<int> utf8ToList(String s) => utf8.encode(s);

AccountEntry _makeEntry(String name) {
  final now = DateTime.now().millisecondsSinceEpoch;
  return AccountEntry(
    id: 'entry-1',
    categoryId: 'cat-1',
    name: name,
    account: 'user-a',
    password: 'secret-password',
    createdAt: now,
    updatedAt: now,
  );
}

/// 小参数 KDF 规格（测试加速）。
class KdfServiceSpec {
  static KdfService get memory1024 =>
      const KdfService(memoryKiB: 1024, iterations: 1, parallelism: 1);
}
