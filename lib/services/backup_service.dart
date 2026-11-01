import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import '../core/ids.dart';
import '../models/entry_filter.dart';
import '../models/vault_models.dart';
import '../models/vault_snapshot.dart';
import 'crypto/cipher.dart';
import 'crypto/kdf.dart';
import 'vault_repository.dart';
import 'vault_store.dart';

/// 加密备份导出与恢复（features/0002）。
///
/// 备份文件 `.vaultly`：文件自包含、带版本号字段，不携带 DEK。
/// 加密复用 ADR 0004 密钥体系：以主密码经 Argon2id（独立盐值）派生备份密钥，
/// AES-256-GCM 加密数据快照。文件布局：
///   magic "VLTB"(4) + formatVersion(u32 LE) + m(u32) + t(u32) + p(u32)
///   + salt(16) + nonce(12) + ciphertext + tag(16)
class BackupService {
  BackupService({CipherService? cipher, KdfService? kdf})
      : _cipher = cipher ?? CipherService(),
        _kdf = kdf ?? const KdfService();

  static const List<int> _magic = [0x56, 0x4C, 0x54, 0x42]; // "VLTB"
  static const int _formatVersion = 1;
  static const int _saltLength = 16;
  static const int _macLength = 16;

  /// 备份文件扩展名（features/0002 待定项决策）。
  static const String fileExtension = '.vaultly';

  final CipherService _cipher;
  final KdfService _kdf;
  final Random _random = Random.secure();

  /// 导出：快照 → 加密字节。
  Future<Uint8List> exportBackup(BackupSnapshot snapshot, String masterPassword) async {
    final salt = _randomBytes(_saltLength);
    final key = await _kdf.deriveKey(masterPassword, salt);
    final box = await _cipher.encrypt(utf8.encode(snapshot.encode()), key);
    final header = BytesBuilder()
      ..add(_magic)
      ..add(_u32(_formatVersion))
      ..add(_u32(_kdf.memoryKiB))
      ..add(_u32(_kdf.iterations))
      ..add(_u32(_kdf.parallelism))
      ..add(salt)
      ..add(box.nonce);
    final out = BytesBuilder()
      ..add(header.toBytes())
      ..add(box.cipherText)
      ..add(box.mac);
    return out.toBytes();
  }

  /// 解析并解密备份文件字节 → 快照。主密码错误或文件损坏抛
  /// [BackupException]，调用方保证现有数据不受影响（features/0002）。
  Future<BackupSnapshot> importBackup(Uint8List bytes, String masterPassword) async {
    final minLen = _magic.length + 4 * 4 + _saltLength + 12 + _macLength;
    if (bytes.length < minLen || !_listStartsWith(bytes, _magic)) {
      throw const BackupException('备份文件格式无效');
    }
    var offset = _magic.length;
    int readU32() {
      final v = bytes[offset] |
          (bytes[offset + 1] << 8) |
          (bytes[offset + 2] << 16) |
          (bytes[offset + 3] << 24);
      offset += 4;
      return v;
    }

    final formatVersion = readU32();
    if (formatVersion != _formatVersion) {
      throw BackupException('不支持的备份格式版本: $formatVersion');
    }
    final m = readU32();
    final t = readU32();
    final p = readU32();
    final salt = bytes.sublist(offset, offset + _saltLength);
    offset += _saltLength;
    final nonce = bytes.sublist(offset, offset + 12);
    offset += 12;
    final body = bytes.sublist(offset);
    if (body.length < _macLength) {
      throw const BackupException('备份文件已损坏');
    }
    final mac = body.sublist(body.length - _macLength);
    final cipherText = body.sublist(0, body.length - _macLength);
    final KdfService kdf;
    if (m == _kdf.memoryKiB && t == _kdf.iterations && p == _kdf.parallelism) {
      kdf = _kdf;
    } else {
      kdf = KdfService(memoryKiB: m, iterations: t, parallelism: p);
    }
    final key = await kdf.deriveKey(masterPassword, salt);
    try {
      final plain = await _cipher.decrypt(
        EncryptedBox(cipherText: cipherText, nonce: nonce, mac: mac),
        key,
      );
      return BackupSnapshot.decode(utf8.decode(plain));
    } on CipherException {
      throw const BackupException('主密码错误或备份文件已损坏');
    }
  }

  /// 快照 → 库状态（映射分类 / 标签名称到 id，必要时新建）。
  VaultState snapshotToState(BackupSnapshot snapshot) {
    final categories = <Category>[];
    final categoryIdByName = <String, String>{};
    var order = 0;
    for (final name in snapshot.categories) {
      final category = Category(
        id: uuidV4(),
        name: name,
        sortOrder: order++,
        builtIn: BuiltInCategories.names.contains(name),
      );
      categories.add(category);
      categoryIdByName[name] = category.id;
    }
    for (final name in BuiltInCategories.names) {
      if (!categoryIdByName.containsKey(name)) {
        final category = Category(
          id: uuidV4(),
          name: name,
          sortOrder: order++,
          builtIn: true,
        );
        categories.add(category);
        categoryIdByName[name] = category.id;
      }
    }
    final tags = <Tag>[];
    final tagIdByName = <String, String>{};
    for (final name in snapshot.tags) {
      final tag = Tag(id: uuidV4(), name: name);
      tags.add(tag);
      tagIdByName[name] = tag.id;
    }
    final entries = <AccountEntry>[];
    final history = <PasswordHistoryItem>[];
    var fallbackTime = DateTime.now().millisecondsSinceEpoch;
    for (final s in snapshot.entries) {
      final createdAt = s.createdAt.millisecondsSinceEpoch;
      fallbackTime += 1;
      final entry = AccountEntry(
        id: s.id.isEmpty ? uuidV4() : s.id,
        categoryId: categoryIdByName[s.category] ??
            (categories.isEmpty ? '' : categories.first.id),
        name: s.name,
        account: s.account,
        password: s.password,
        totpSecret: s.totp?.secret ?? '',
        totpAlgorithm: TotpAlgorithm.values.firstWhere(
          (a) =>
              a.name.toUpperCase() ==
              (s.totp?.algorithm ?? 'SHA1').toUpperCase(),
          orElse: () => TotpAlgorithm.sha1,
        ),
        totpDigits: s.totp?.digits ?? 6,
        totpPeriod: s.totp?.period ?? 30,
        note: s.note,
        icon: s.icon,
        color: s.color,
        favorite: s.favorite,
        createdAt: createdAt <= 0 ? fallbackTime : createdAt,
        updatedAt: s.updatedAt.millisecondsSinceEpoch <= 0
            ? fallbackTime
            : s.updatedAt.millisecondsSinceEpoch,
        deletedAt: s.deletedAt?.millisecondsSinceEpoch,
        tagIds: s.tags.map((n) => tagIdByName[n]).whereType<String>().toList(),
      );
      entries.add(entry);
      for (final h in s.history) {
        history.add(
          PasswordHistoryItem(
            id: uuidV4(),
            entryId: entry.id,
            password: h.password,
            changedAt: h.changedAt.millisecondsSinceEpoch,
          ),
        );
      }
    }
    return VaultState(
      entries: entries,
      categories: categories,
      tags: tags,
      passwordHistory: history,
    );
  }

  /// 从当前库状态构造快照（转发便捷入口）。
  BackupSnapshot snapshotFromRepository(VaultRepository repo) {
    final s = repo.snapshot;
    return BackupSnapshot.fromState(
      entries: _allEntries(repo),
      categoryList: s.categories,
      tagList: s.tags,
      history: _allHistory(repo),
    );
  }

  Uint8List _randomBytes(int length) {
    final bytes = Uint8List(length);
    for (var i = 0; i < length; i++) {
      bytes[i] = _random.nextInt(256);
    }
    return bytes;
  }

  Uint8List _u32(int value) => Uint8List.fromList([
        value & 0xff,
        (value >> 8) & 0xff,
        (value >> 16) & 0xff,
        (value >> 24) & 0xff,
      ]);

  static bool _listStartsWith(List<int> bytes, List<int> prefix) {
    if (bytes.length < prefix.length) {
      return false;
    }
    for (var i = 0; i < prefix.length; i++) {
      if (bytes[i] != prefix[i]) {
        return false;
      }
    }
    return true;
  }
}

/// 仓库未导出的全量枚举入口（避免 repository 暴露内部状态）。
List<AccountEntry> _allEntries(VaultRepository repo) {
  // snapshot 已按过滤条件返回全部非删除条目；导出需要含回收站的全部条目。
  final all = <AccountEntry>[];
  all.addAll(repo.filteredEntries(const EntryFilter()));
  all.addAll(repo.filteredEntries(const EntryFilter(trash: true)));
  return all;
}

List<PasswordHistoryItem> _allHistory(VaultRepository repo) {
  final result = <PasswordHistoryItem>[];
  for (final e in _allEntries(repo)) {
    result.addAll(repo.historyFor(e.id));
  }
  return result;
}

class BackupException implements Exception {
  const BackupException(this.message);
  final String message;

  @override
  String toString() => message;
}
