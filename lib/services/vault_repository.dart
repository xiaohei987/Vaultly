import 'dart:async';
import 'dart:typed_data';

import '../core/ids.dart';
import '../models/entry_filter.dart';
import '../models/vault_models.dart';
import 'vault_store.dart';

/// VaultRepository（契约：docs/spec/interfaces/0001-账号条目数据模型.md）。
///
/// 存储门面：响应式列表、CRUD、软删除 / 恢复 / 彻底删除、密码历史
/// （更新 password 自动写入并裁剪至保留条数）、分类与标签管理。
/// 所有变更后广播新快照；[dek] 由解锁会话持有、仅在内存。
class VaultRepository {
  VaultRepository({required VaultStore store, required this.passwordHistoryLimit})
      : _store = store;

  static const int defaultHistoryLimit = 10;

  final VaultStore _store;
  final int passwordHistoryLimit;

  final _controller = StreamController<VaultSnapshot>.broadcast();
  Uint8List? _dek;

  /// 解锁后的 DEK（仅内存持有；锁定即清除）。
  Uint8List? get dek => _dek;
  set dek(Uint8List? value) => _dek = value;

  bool get isUnlocked => _dek != null && _store.isLoaded;

  Uint8List get _key {
    final k = _dek;
    if (k == null) {
      throw StateError('Vault 未解锁');
    }
    return k;
  }

  /// 响应式全量快照流（UI 按订阅者的 filter 过滤）。
  Stream<VaultSnapshot> get stream => _controller.stream;

  VaultSnapshot get snapshot => _filtered(const EntryFilter());

  /// 响应式列表：按 [filter] 过滤（分类 / 标签 / 收藏 / 回收站 / 关键字）。
  Stream<List<AccountEntry>> watchEntries({EntryFilter filter = const EntryFilter()}) {
    return stream.map((_) => filteredEntries(filter));
  }

  List<AccountEntry> filteredEntries(EntryFilter filter) {
    final entries = _filtered(filter).entries;
    return entries;
  }

  VaultSnapshot _filtered(EntryFilter filter) {
    final s = _store.state;
    var entries = s.entries.where((e) {
      if (filter.trash) {
        if (e.deletedAt == null) {
          return false;
        }
      } else if (e.deletedAt != null) {
        return false;
      }
      if (filter.categoryId != null && e.categoryId != filter.categoryId) {
        return false;
      }
      if (filter.tagId != null && !e.tagIds.contains(filter.tagId)) {
        return false;
      }
      if (filter.favoritesOnly && !e.favorite) {
        return false;
      }
      final kw = filter.keyword.trim().toLowerCase();
      if (kw.isNotEmpty) {
        final category = s.categoryById(e.categoryId);
        final hit = e.name.toLowerCase().contains(kw) ||
            e.account.toLowerCase().contains(kw) ||
            (category?.name.toLowerCase().contains(kw) ?? false) ||
            e.note.toLowerCase().contains(kw);
        if (!hit) {
          return false;
        }
      }
      return true;
    }).toList();
    // 收藏置顶，其后按更新时间倒序。
    entries.sort((a, b) {
      if (a.favorite != b.favorite) {
        return a.favorite ? -1 : 1;
      }
      return b.updatedAt.compareTo(a.updatedAt);
    });
    return VaultSnapshot(
      entries: entries,
      categories: [...s.categories]..sort((a, b) => a.sortOrder.compareTo(b.sortOrder)),
      tags: [...s.tags]..sort((a, b) => a.name.compareTo(b.name)),
    );
  }

  Future<void> _broadcast() async {
    _controller.add(_filtered(const EntryFilter()));
    await Future<void>.value();
  }

  // ---- 条目 ----

  /// 新增或保存条目；更新 [AccountEntry.password] 时自动写入密码历史
  /// 并裁剪至保留条数（interfaces/0001）。
  Future<void> upsertEntry(AccountEntry entry, {AccountEntry? previous}) async {
    final dek = _key;
    final now = DateTime.now().millisecondsSinceEpoch;
    await _store.mutate(dek, (s) {
      final idx = s.entries.indexWhere((e) => e.id == entry.id);
      final saved = idx >= 0
          ? entry.copyWith(updatedAt: now)
          : entry.copyWith(updatedAt: now);
      if (idx >= 0) {
        s.entries[idx] = saved;
      } else {
        s.entries.add(saved);
      }
      // 密码历史：仅在既有条目密码被修改时记录旧值。
      if (idx >= 0 &&
          previous != null &&
          previous.password.isNotEmpty &&
          previous.password != saved.password) {
        s.passwordHistory.add(
          PasswordHistoryItem(
            id: uuidV4(),
            entryId: entry.id,
            password: previous.password,
            changedAt: now,
          ),
        );
        _trimHistory(s, entry.id);
      }
    });
    await _broadcast();
  }

  void _trimHistory(VaultState s, String entryId) {
    final forEntry = s.passwordHistory
        .where((h) => h.entryId == entryId)
        .toList()
      ..sort((a, b) => b.changedAt.compareTo(a.changedAt));
    if (forEntry.length > passwordHistoryLimit) {
      final removeIds = forEntry.skip(passwordHistoryLimit).map((h) => h.id).toSet();
      s.passwordHistory.removeWhere((h) => removeIds.contains(h.id));
    }
  }

  /// 指定条目的密码历史（新→旧）。
  List<PasswordHistoryItem> historyFor(String entryId) {
    final list = _store.state.passwordHistory
        .where((h) => h.entryId == entryId)
        .toList()
      ..sort((a, b) => b.changedAt.compareTo(a.changedAt));
    return list;
  }

  /// 查询单个条目。
  AccountEntry? entryById(String id) {
    for (final e in _store.state.entries) {
      if (e.id == id) {
        return e;
      }
    }
    return null;
  }

  /// 软删除（进回收站，写 deleted_at）。
  Future<void> delete(String id) async {
    final dek = _key;
    final now = DateTime.now().millisecondsSinceEpoch;
    await _store.mutate(dek, (s) {
      final idx = s.entries.indexWhere((e) => e.id == id);
      if (idx >= 0) {
        s.entries[idx] = s.entries[idx].copyWith(deletedAt: now);
      }
    });
    await _broadcast();
  }

  /// 从回收站恢复。
  Future<void> restore(String id) async {
    final dek = _key;
    await _store.mutate(dek, (s) {
      final idx = s.entries.indexWhere((e) => e.id == id);
      if (idx >= 0) {
        s.entries[idx] = s.entries[idx].copyWith(clearDeletedAt: true);
      }
    });
    await _broadcast();
  }

  /// 彻底删除（级联删除密码历史与标签关联；二次确认由 UI 层负责）。
  Future<void> purge(String id) async {
    final dek = _key;
    await _store.mutate(dek, (s) {
      s.entries.removeWhere((e) => e.id == id);
      s.passwordHistory.removeWhere((h) => h.entryId == id);
    });
    await _broadcast();
  }

  /// 使用同一密码的其他非删除条目数（弱密码「重复使用」检测用）。
  int reuseCount(String entryId, String password) {
    if (password.isEmpty) {
      return 0;
    }
    return _store.state.entries
        .where((e) => e.deletedAt == null && e.password == password)
        .length;
  }

  // ---- 分类 ----

  Future<Category> createCategory(String name) async {
    final dek = _key;
    final trimmed = name.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError('分类名不能为空');
    }
    _ensureUniqueCategoryName(_store.state, trimmed);
    final category = Category(
      id: uuidV4(),
      name: trimmed,
      sortOrder: _store.state.categories.length,
      builtIn: false,
    );
    await _store.mutate(dek, (s) => s.categories.add(category));
    await _broadcast();
    return category;
  }

  /// 删除自定义分类；预置分类与仍有条目的分类拒绝删除。
  Future<void> deleteCategory(String id) async {
    final dek = _key;
    final s = _store.state;
    final category = s.categoryById(id);
    if (category == null) {
      return;
    }
    if (category.builtIn) {
      throw StateError('预置分类不可删除');
    }
    final hasEntries = s.entries.any((e) => e.categoryId == id);
    if (hasEntries) {
      throw StateError('分类下仍有条目，无法删除');
    }
    await _store.mutate(dek, (s2) => s2.categories.removeWhere((c) => c.id == id));
    await _broadcast();
  }

  void _ensureUniqueCategoryName(VaultState s, String name) {
    for (final c in s.categories) {
      if (c.name == name) {
        throw StateError('分类已存在');
      }
    }
  }

  // ---- 标签 ----

  Future<Tag> createTag(String name) async {
    final dek = _key;
    final trimmed = name.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError('标签名不能为空');
    }
    for (final t in _store.state.tags) {
      if (t.name == trimmed) {
        return t;
      }
    }
    final tag = Tag(id: uuidV4(), name: trimmed);
    await _store.mutate(dek, (s) => s.tags.add(tag));
    await _broadcast();
    return tag;
  }

  /// 删除标签（条目上的关联随之消失）。
  Future<void> deleteTag(String id) async {
    final dek = _key;
    await _store.mutate(dek, (s) {
      s.tags.removeWhere((t) => t.id == id);
      for (var i = 0; i < s.entries.length; i++) {
        if (s.entries[i].tagIds.contains(id)) {
          s.entries[i] = s.entries[i]
              .copyWith(tagIds: s.entries[i].tagIds.where((t) => t != id).toList());
        }
      }
    });
    await _broadcast();
  }

  /// 重复检测：按「账号 + 名称」识别疑似重复（features/0003）。
  List<AccountEntry> findDuplicates({required String name, required String account}) {
    final n = name.trim().toLowerCase();
    final a = account.trim().toLowerCase();
    if (n.isEmpty && a.isEmpty) {
      return const [];
    }
    return _store.state.entries.where((e) {
      if (e.deletedAt != null) {
        return false;
      }
      final en = e.name.trim().toLowerCase();
      final ea = e.account.trim().toLowerCase();
      if (a.isEmpty) {
        return en == n;
      }
      if (n.isEmpty) {
        return ea == a;
      }
      return ea == a && en == n;
    }).toList();
  }

  /// 批量导入条目（CSV 导入 / 备份恢复共用）。返回实际导入条数。
  Future<int> addEntries(List<AccountEntry> entries,
      {List<PasswordHistoryItem> history = const []}) async {
    if (entries.isEmpty) {
      return 0;
    }
    final dek = _key;
    await _store.mutate(dek, (s) {
      s.entries.addAll(entries);
      s.passwordHistory.addAll(history);
    });
    await _broadcast();
    return entries.length;
  }

  /// 备份恢复用：整库替换（覆盖当前库）。仅接受完整快照。
  Future<void> replaceAll(VaultState replacement) async {
    final dek = _key;
    await _store.mutate(dek, (s) {
      s.entries
        ..clear()
        ..addAll(replacement.entries);
      s.categories
        ..clear()
        ..addAll(replacement.categories);
      s.tags
        ..clear()
        ..addAll(replacement.tags);
      s.passwordHistory
        ..clear()
        ..addAll(replacement.passwordHistory);
    });
    await _broadcast();
  }

  /// 锁定：丢弃 DEK 引用与内存明文状态。
  void lock() {
    _dek = null;
    _store.lock();
  }

  Future<void> dispose() async {
    await _controller.close();
  }
}

/// 广播给 UI 的库快照（已过滤后的条目 + 全量分类/标签）。
class VaultSnapshot {
  const VaultSnapshot({
    required this.entries,
    required this.categories,
    required this.tags,
  });

  final List<AccountEntry> entries;
  final List<Category> categories;
  final List<Tag> tags;
}
