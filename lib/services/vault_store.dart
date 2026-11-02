import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../core/ids.dart';
import 'crypto/cipher.dart';
import '../models/vault_models.dart';

/// 加密库存储引擎。
///
/// 全库状态（条目 / 分类 / 标签 / 关联 / 密码历史）序列化为 JSON 快照，
/// 以 AES-256-GCM 整体加密落盘（ADR 0004 / ADR 0003 的页级加密在此环境
/// 以文件级 AEAD 等价实现，验收标准「本地数据库文件不可直接读出明文凭据」
/// 由该层保证）。写入采用临时文件 + 原子改名。
///
/// 文件布局：magic(4) "VLY1" + formatVersion(1) + nonce(12) + ciphertext+tag。
class VaultStore {
  VaultStore({required this.file, CipherService? cipher})
      : _cipher = cipher ?? CipherService();

  static const List<int> _magic = [0x56, 0x4C, 0x59, 0x31]; // "VLY1"
  static const int _formatVersion = 1;
  static const int _nonceLength = 12;
  static const int _macLength = 16;

  final File file;
  final CipherService _cipher;

  /// 内存中的库状态；未加载时为 null。
  VaultState? _state;

  VaultState get state {
    final s = _state;
    if (s == null) {
      throw StateError('Vault 尚未解锁加载');
    }
    return s;
  }

  bool get isLoaded => _state != null;

  /// 用 DEK 解密加载库文件。文件不存在时以全新状态初始化。
  Future<void> load(List<int> dek) async {
    if (!file.existsSync()) {
      _state = VaultState.initial();
      await flush(dek);
      return;
    }
    final bytes = file.readAsBytesSync();
    if (bytes.length < _magic.length + 1 + _nonceLength ||
        !_listEquals(bytes.sublist(0, 4), _magic)) {
      throw const CipherException('库文件格式无效');
    }
    final version = bytes[4];
    if (version != _formatVersion) {
      throw CipherException('不支持的库文件版本: $version');
    }
    final nonce = bytes.sublist(5, 5 + _nonceLength);
    final body = bytes.sublist(5 + _nonceLength);
    if (body.length < _macLength) {
      throw const CipherException('库文件已损坏');
    }
    final mac = body.sublist(body.length - _macLength);
    final cipherText = body.sublist(0, body.length - _macLength);
    final plain = await _cipher.decrypt(
      EncryptedBox(cipherText: cipherText, nonce: nonce, mac: mac),
      dek,
    );
    _state = VaultState.fromJson(
      jsonDecode(utf8.decode(plain)) as Map<String, Object?>,
    );
    // 旧版本库文件平滑升级：补齐新增预置类型分类、降级退出的旧预置分类，
    // 有变更立即落盘，保证后续加载不再重复迁移。
    if (_state!.ensureBuiltInCategories()) {
      await flush(dek);
    }
  }

  /// 将当前状态加密写盘（原子替换）。
  Future<void> flush(List<int> dek) async {
    final s = _state;
    if (s == null) {
      throw StateError('Vault 尚未解锁加载');
    }
    final jsonBytes = utf8.encode(jsonEncode(s.toJson()));
    final box = await _cipher.encrypt(jsonBytes, dek);
    final out = BytesBuilder()
      ..add(_magic)
      ..addByte(_formatVersion)
      ..add(box.nonce)
      ..add(box.cipherText)
      ..add(box.mac);
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsBytes(out.toBytes(), flush: true);
    await tmp.rename(file.path);
  }

  /// 修改状态并写盘的统一入口。
  Future<void> mutate(List<int> dek, void Function(VaultState) action) async {
    final s = state;
    action(s);
    await flush(dek);
  }

  /// 释放内存中的明文状态（锁定时调用）。
  void lock() {
    _state = null;
  }

  static bool _listEquals(List<int> a, List<int> b) {
    if (a.length != b.length) {
      return false;
    }
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) {
        return false;
      }
    }
    return true;
  }
}

/// 库内全量状态。
class VaultState {
  VaultState({
    required this.entries,
    required this.categories,
    required this.tags,
    required this.passwordHistory,
  });

  final List<AccountEntry> entries;
  final List<Category> categories;
  final List<Tag> tags;
  final List<PasswordHistoryItem> passwordHistory;

  factory VaultState.initial() {
    final categories = BuiltInCategories.names
        .asMap()
        .map(
          (i, name) => MapEntry(
            i,
            Category(
              id: uuidV4(),
              name: name,
              sortOrder: i,
              builtIn: true,
            ),
          ),
        )
        .values
        .toList();
    return VaultState(
      entries: [],
      categories: categories,
      tags: [],
      passwordHistory: [],
    );
  }

  Category? categoryById(String id) {
    for (final c in categories) {
      if (c.id == id) {
        return c;
      }
    }
    return null;
  }

  /// 幂等补齐预置类型分类（interfaces/0001）：
  /// - 缺失的预置分类按当前最大 sortOrder 递增追加（builtIn: true）；
  /// - 不再属于预置清单的历史预置分类（旧版本的品牌分类）降级为普通
  ///   分类（builtIn: false），条目引用保持有效，用户可自行删除。
  ///
  /// 返回是否有变更，供调用方决定是否落盘；重复调用无副作用。
  bool ensureBuiltInCategories() {
    var changed = false;
    final existingNames = {for (final c in categories) c.name};
    var nextSort = 0;
    for (final c in categories) {
      if (c.sortOrder >= nextSort) {
        nextSort = c.sortOrder + 1;
      }
    }
    for (final name in BuiltInCategories.names) {
      if (!existingNames.contains(name)) {
        final category = Category(
          id: uuidV4(),
          name: name,
          sortOrder: nextSort++,
          builtIn: true,
        );
        categories.add(category);
        existingNames.add(name);
        changed = true;
      }
    }
    for (var i = 0; i < categories.length; i++) {
      final c = categories[i];
      if (c.builtIn && !BuiltInCategories.names.contains(c.name)) {
        categories[i] = c.copyWith(builtIn: false);
        changed = true;
      }
    }
    return changed;
  }

  Tag? tagById(String id) {
    for (final t in tags) {
      if (t.id == id) {
        return t;
      }
    }
    return null;
  }

  Map<String, Object?> toJson() => {
        'entries': entries.map((e) => e.toJson()).toList(),
        'categories': categories.map((c) => c.toJson()).toList(),
        'tags': tags.map((t) => t.toJson()).toList(),
        'passwordHistory': passwordHistory.map((h) => h.toJson()).toList(),
      };

  static VaultState fromJson(Map<String, Object?> json) {
    return VaultState(
      entries: ((json['entries'] ?? const []) as List)
          .map((e) => AccountEntry.fromJson(e as Map<String, Object?>))
          .toList(),
      categories: ((json['categories'] ?? const []) as List)
          .map((e) => Category.fromJson(e as Map<String, Object?>))
          .toList(),
      tags: ((json['tags'] ?? const []) as List)
          .map((e) => Tag.fromJson(e as Map<String, Object?>))
          .toList(),
      passwordHistory: ((json['passwordHistory'] ?? const []) as List)
          .map((e) => PasswordHistoryItem.fromJson(e as Map<String, Object?>))
          .toList(),
    );
  }
}
