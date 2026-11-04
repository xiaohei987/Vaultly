import 'dart:typed_data';

import 'package:kpasslib/kpasslib.dart';

import '../../core/ids.dart';
import '../../models/vault_models.dart';
import '../vault_repository.dart';
import 'brand_icon_codec.dart';
import 'kdbx_field_map.dart';

/// KDBX 导入合并服务（features/0007，ADR 0011）。
///
/// 流程严格分两步：
/// 1. [parse]：解密解析 KDBX → [KdbxImportData]（纯内存，不触碰库）。
///    库密码错误或文件损坏抛 [KdbxImportException]，现有库数据不受影响
///    （解析校验先于任何写入）。
/// 2. [mergeInto]：确认后经 [VaultRepository.mutateState] 单事务合并。
///
/// 合并语义（Vaultly 中心副本）：
/// - Entry UUID 已存在 → 按条目修改时间取新做字段级更新；不存在 → 新增；
/// - 分类 / 标签按名映射去重（复用既有同名，缺失则新建）；
/// - KDBX 侧删除（回收站组）不触发 Vaultly 侧删除；
/// - 密码历史并入 Vaultly 密码历史并按保留上限截断；
/// - 品牌图标经归一化 PNG 哈希反查恢复品牌引用；外来图标回退默认图标，
///   字节不落入 Vaultly 库。
class KdbxImportService {
  KdbxImportService({BrandIconCodec? brandCodec, int? historyLimit})
      : _brandCodec = brandCodec ?? BrandIconCodec(),
        _historyLimit = historyLimit ?? VaultRepository.defaultHistoryLimit;

  final BrandIconCodec _brandCodec;

  /// 密码历史保留上限（与 Vaultly 契约一致）。
  final int _historyLimit;

  /// 解析 KDBX 字节 → 导入数据。不修改任何库状态。
  Future<KdbxImportData> parse(Uint8List bytes, String libraryPassword) async {
    final credentials = KdbxCredentials(
      password: ProtectedData.fromString(libraryPassword),
    );
    final KdbxDatabase db;
    try {
      db = await KdbxDatabase.fromBytes(data: bytes, credentials: credentials);
    } on KdbxError catch (_) {
      throw const KdbxImportException('库密码错误或文件已损坏');
    } on Object catch (_) {
      throw const KdbxImportException('文件解析失败：不是有效的 KDBX 文件');
    }

    // 品牌哈希反查表（导入一次性构建）。
    final hashIndex = await _brandCodec.buildHashIndex();
    final iconBytesByUuid = <String, List<int>>{
      for (final e in db.meta.customIcons.entries) e.key.string: e.value.data,
    };

    // 回收站子树（KDBX 侧删除）不导入。
    final recycleBinUuid = db.meta.recycleBinUuid?.string;
    final entries = <KdbxIncomingEntry>[];
    var groupCount = 0;
    var historyCount = 0;
    for (final group in db.root.allGroups) {
      if (_inRecycleBin(group, recycleBinUuid)) {
        continue;
      }
      groupCount++;
      final categoryName = _categoryNameOf(group);
      for (final entry in group.entries) {
        final incoming = _convertEntry(entry, categoryName, hashIndex,
            iconBytesByUuid);
        if (incoming != null) {
          entries.add(incoming);
          historyCount += incoming.history.length;
        }
      }
    }
    // root 直挂条目（无分组）：归入「其他」。
    for (final entry in db.root.entries) {
      final incoming =
          _convertEntry(entry, null, hashIndex, iconBytesByUuid);
      if (incoming != null) {
        entries.add(incoming);
        historyCount += incoming.history.length;
      }
    }
    return KdbxImportData(
      entries: entries,
      groupCount: groupCount,
      historyCount: historyCount,
    );
  }

  /// 把解析结果合并进当前库（单事务）。返回合并统计。
  Future<KdbxMergeResult> mergeInto({
    required KdbxImportData data,
    required VaultRepository repo,
  }) async {
    final result = KdbxMergeResult();
    await repo.mutateState((state) {
      // 分类 / 标签按名映射：复用既有同名，缺失则新建。
      final categoryIdByName = <String, String>{
        for (final c in state.categories) c.name: c.id,
      };
      final tagIdByName = <String, String>{
        for (final t in state.tags) t.name: t.id,
      };

      for (final incoming in data.entries) {
        final categoryName = incoming.categoryName ?? '其他';
        var categoryId = categoryIdByName[categoryName];
        if (categoryId == null) {
          final category = Category(
            id: uuidV4(),
            name: categoryName,
            sortOrder: state.categories.length,
            builtIn: BuiltInCategories.names.contains(categoryName),
          );
          state.categories.add(category);
          categoryIdByName[categoryName] = category.id;
          categoryId = category.id;
          result.categoriesAdded++;
        }
        final tagIds = <String>[];
        for (final tagName in incoming.tagNames) {
          var tagId = tagIdByName[tagName];
          if (tagId == null) {
            final tag = Tag(id: uuidV4(), name: tagName);
            state.tags.add(tag);
            tagIdByName[tagName] = tag.id;
            tagId = tag.id;
            result.tagsAdded++;
          }
          tagIds.add(tagId);
        }

        final existingIdx =
            state.entries.indexWhere((e) => e.id == incoming.entry.id);
        if (existingIdx < 0) {
          state.entries.add(incoming.entry.copyWith(
            categoryId: categoryId,
            tagIds: tagIds,
          ));
          result.added++;
        } else {
          final existing = state.entries[existingIdx];
          // 以条目修改时间取新：旧版本不覆盖新修改（ADR 0011）。
          if (incoming.entry.updatedAt > existing.updatedAt) {
            // 密码被外部修改时，被替换的旧密码并入 Vaultly 密码历史
            // （与 upsertEntry 的历史语义一致；按 (password, changedAt) 去重）。
            if (existing.password.isNotEmpty &&
                existing.password != incoming.entry.password) {
              final displaced = PasswordHistoryItem(
                id: uuidV4(),
                entryId: existing.id,
                password: existing.password,
                changedAt: incoming.entry.updatedAt,
              );
              final key = '${displaced.password}:${displaced.changedAt}';
              if (!state.passwordHistory.any(
                (h) => h.entryId == existing.id &&
                    '${h.password}:${h.changedAt}' == key,
              )) {
                state.passwordHistory.add(displaced);
              }
            }
            state.entries[existingIdx] = existing.copyWith(
              categoryId: categoryId,
              name: incoming.entry.name,
              account: incoming.entry.account,
              password: incoming.entry.password,
              totpSecret: incoming.entry.totpSecret,
              totpAlgorithm: incoming.entry.totpAlgorithm,
              totpDigits: incoming.entry.totpDigits,
              totpPeriod: incoming.entry.totpPeriod,
              note: incoming.entry.note,
              icon: incoming.entry.icon,
              favorite: incoming.entry.favorite,
              updatedAt: incoming.entry.updatedAt,
              tagIds: tagIds,
              // 软删除由 Vaultly 侧管理：不因 KDBX 侧状态变化恢复或删除。
            );
            result.updated++;
          } else {
            result.skipped++;
          }
        }

        // 密码历史并入：按 (password, changedAt) 去重，新→旧保留上限截断。
        final existingForEntry = state.passwordHistory
            .where((h) => h.entryId == incoming.entry.id)
            .toList();
        final seen = <String>{};
        final mergedHistory = <PasswordHistoryItem>[];
        for (final h in [...existingForEntry, ...incoming.history]) {
          final key = '${h.password}:${h.changedAt}';
          if (seen.add(key)) {
            mergedHistory.add(h);
          }
        }
        mergedHistory.sort((a, b) => b.changedAt.compareTo(a.changedAt));
        final kept = mergedHistory.take(_historyLimit).toList();
        state.passwordHistory
            .removeWhere((h) => h.entryId == incoming.entry.id);
        state.passwordHistory.addAll(kept);
      }
    });
    return result;
  }

  /// KDBX 条目 → Vaultly 形态。空 Title 条目跳过（KDBX 惯例空条目无意义）。
  KdbxIncomingEntry? _convertEntry(
    KdbxEntry entry,
    String? categoryName,
    Map<String, String> hashIndex,
    Map<String, List<int>> iconBytesByUuid,
  ) {
    String fieldText(String key) => entry.fields[key]?.text ?? '';
    final name = fieldText(KdbxFieldKeys.title);
    if (name.trim().isEmpty) {
      return null;
    }
    final otp = decodeOtpUri(fieldText(KdbxFieldKeys.otp));

    // 品牌恢复：自定义图标 PNG 哈希反查；未命中回退默认图标（空串）。
    var iconSlug = '';
    final iconUuid = entry.customIcon?.string;
    if (iconUuid != null) {
      final bytes = iconBytesByUuid[iconUuid];
      if (bytes != null) {
        iconSlug = hashIndex[_brandCodec.hashBytes(bytes)] ?? '';
      }
    }

    final tagNames = <String>[...?entry.tags]..remove(favoriteTagName);
    final history = entry.history
        .map((h) => h.fields[KdbxFieldKeys.password]?.text ?? '')
        .toList()
        .asMap()
        .entries
        .where((e) => e.value.isNotEmpty)
        .map((e) => PasswordHistoryItem(
              id: uuidV4(),
              entryId: vaultlyIdFromUuid(entry.uuid),
              password: e.value,
              changedAt: _msOf(entry.history[e.key].times.modification) ?? 0,
            ))
        .toList();

    return KdbxIncomingEntry(
      entry: AccountEntry(
        id: vaultlyIdFromUuid(entry.uuid),
        categoryId: '',
        name: name,
        account: fieldText(KdbxFieldKeys.userName),
        password: fieldText(KdbxFieldKeys.password),
        totpSecret: otp?.secret ?? '',
        totpAlgorithm: otp?.algorithm ?? TotpAlgorithm.sha1,
        totpDigits: otp?.digits ?? 6,
        totpPeriod: otp?.period ?? 30,
        note: fieldText(KdbxFieldKeys.notes),
        icon: iconSlug,
        color: '',
        favorite: (entry.tags ?? const []).contains(favoriteTagName),
        createdAt: _msOf(entry.times.creation) ??
            DateTime.now().millisecondsSinceEpoch,
        updatedAt:
            _msOf(entry.times.modification) ??
                DateTime.now().millisecondsSinceEpoch,
        deletedAt: null,
        tagIds: const [],
      ),
      categoryName: categoryName,
      tagNames: tagNames,
      history: history,
    );
  }

  int? _msOf(KdbxTime time) {
    final t = time.time;
    if (t == null) {
      return null;
    }
    return t.toUtc().millisecondsSinceEpoch;
  }

  /// 分组对应的分类名：取 root 下顶层分组名；root 直挂返回 null（归「其他」）。
  String? _categoryNameOf(KdbxGroup group) {
    KdbxGroup? current = group;
    KdbxGroup? parent = group.parent;
    while (parent != null) {
      if (parent.parent == null) {
        // current 是 root 的直接子分组。
        return current?.name;
      }
      current = parent;
      parent = parent.parent;
    }
    return null;
  }

  bool _inRecycleBin(KdbxGroup group, String? recycleBinUuid) {
    if (recycleBinUuid == null) {
      return false;
    }
    KdbxGroup? current = group;
    while (current != null) {
      if (current.uuid.string == recycleBinUuid) {
        return true;
      }
      current = current.parent;
    }
    return false;
  }
}

/// 合并导入的条目形态：Vaultly 条目 + 待映射的分类名 / 标签名 / 密码历史。
class KdbxIncomingEntry {
  const KdbxIncomingEntry({
    required this.entry,
    required this.categoryName,
    required this.tagNames,
    required this.history,
  });

  final AccountEntry entry;

  /// 所属分组的分类名（root 直挂为 null，合并时归「其他」）。
  final String? categoryName;
  final List<String> tagNames;
  final List<PasswordHistoryItem> history;
}

/// 解析结果：待合并条目与预览计数。
class KdbxImportData {
  const KdbxImportData({
    required this.entries,
    required this.groupCount,
    required this.historyCount,
  });

  final List<KdbxIncomingEntry> entries;

  /// 分组数（不含 root 与回收站）。
  final int groupCount;
  final int historyCount;

  int get entryCount => entries.length;
}

/// 合并统计。
class KdbxMergeResult {
  int added = 0;
  int updated = 0;
  int skipped = 0;
  int categoriesAdded = 0;
  int tagsAdded = 0;
}

/// 导入失败（密码错误 / 文件损坏 / 非法格式）。
class KdbxImportException implements Exception {
  const KdbxImportException(this.message);
  final String message;

  @override
  String toString() => message;
}
