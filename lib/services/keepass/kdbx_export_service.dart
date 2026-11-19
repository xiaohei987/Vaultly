import 'dart:typed_data';

import 'package:kpasslib/kpasslib.dart';

import '../../core/brands.dart';
import '../../models/vault_models.dart';
import '../vault_repository.dart' show FullVaultData;
import 'brand_icon_codec.dart';
import 'kdbx_field_map.dart';

/// KDBX 导出服务（features/0007，ADR 0011）：
/// Vaultly 库全量活动条目 → KDBX 4（Argon2id KDF）字节。
///
/// - 回收站条目不导出；密码历史写入 Entry History；
/// - 品牌图标按需嵌入 Meta.CustomIcons（确定性 UUID 按品牌去重）；
/// - 库密码由用户独立设定；本导出服务不保存，自动恢复凭据见 ADR 0012；
/// - 本服务不打印任何条目明文、密码或派生密钥（规范 4.4 红线）。
class KdbxExportService {
  KdbxExportService({BrandIconCodec? brandCodec})
      : _brandCodec = brandCodec ?? BrandIconCodec();

  /// 导出文件名前缀（文件名带时间戳，调用方拼接）。
  static const String fileNamePrefix = 'vaultly';

  /// 导出文件扩展名。
  static const String fileExtension = '.kdbx';

  final BrandIconCodec _brandCodec;

  /// 导出为 KDBX 4.1 字节。
  ///
  /// [data] 为库全量数据（服务内部过滤回收站）；[libraryPassword] 为
  /// KeePass 库密码（独立于主密码，由调用方从 UI 取得、不落盘）。
  Future<Uint8List> exportKdbx({
    required FullVaultData data,
    required String libraryPassword,
  }) async {
    final credentials = KdbxCredentials(
      password: ProtectedData.fromString(libraryPassword),
    );
    final db = KdbxDatabase.create(credentials: credentials, name: 'Vaultly');
    // ADR 0011：KDF 固定 Argon2id（kpasslib 默认 Argon2d，显式覆盖）。
    db.header.kdf = KdfId.argon2id;

    final active = data.entries.where((e) => e.deletedAt == null).toList();

    // ---- 软删条目 → KDBX 墓碑（DeletedObjects，验收修正）----
    // 让支持合并的客户端（KeePass 2.x / KeePassXC / Strongbox）在双向
    // 同步时尊重 Vaultly 侧删除，不把已删条目复活回托管文件。
    for (final deleted in data.entries) {
      if (deleted.deletedAt == null) {
        continue;
      }
      db.deletedObjects[entryUuidFromVaultlyId(deleted.id)] = KdbxTime(
        DateTime.fromMillisecondsSinceEpoch(deleted.deletedAt!, isUtc: true),
      );
    }

    // ---- 品牌图标：仅嵌入实际引用的品牌，按 slug 天然去重 ----
    final iconUuids = <String, KdbxUuid>{};
    for (final slug in active
        .map((e) => e.icon)
        .where((s) => s.isNotEmpty && BrandCatalog.bySlug(s) != null)
        .toSet()) {
      final uuid = _brandCodec.uuidFor(slug);
      final png = await _brandCodec.normalizePng(slug);
      if (png == null) {
        // 渲染失败的品牌降级为默认图标，不阻断导出。
        continue;
      }
      iconUuids[slug] = uuid;
      db.meta.customIcons[uuid] = KdbxCustomIcon(data: png, name: slug);
    }

    // ---- 分类 → 分组（按名映射，预置与用户分类同规则） ----
    final groupByCategoryId = <String, KdbxGroup>{};
    final usedCategoryIds = active.map((e) => e.categoryId).toSet();
    for (final category in data.categories) {
      if (!usedCategoryIds.contains(category.id)) {
        continue;
      }
      groupByCategoryId[category.id] = db.createGroup(
        parent: db.root,
        name: category.name,
      );
    }
    // 分类缺失（异常数据兜底）：归入 root 直接放置。

    // ---- 条目 ----
    final historyByEntry = <String, List<PasswordHistoryItem>>{};
    for (final item in data.history) {
      historyByEntry.putIfAbsent(item.entryId, () => []).add(item);
    }
    final tagNameById = <String, String>{
      for (final t in data.tags) t.id: t.name,
    };

    for (final entry in active) {
      final group = groupByCategoryId[entry.categoryId] ?? db.root;
      final kdbxEntry = db.createEntry(parent: group);
      kdbxEntry.uuid = entryUuidFromVaultlyId(entry.id);
      _fillFields(kdbxEntry, entry);
      _fillTags(kdbxEntry, entry, tagNameById);
      final iconUuid = iconUuids[entry.icon];
      if (iconUuid != null) {
        kdbxEntry.customIcon = iconUuid;
      }
      _fillTimes(kdbxEntry, entry);

      // 密码历史 → Entry History（旧 → 新，逐条快照并回写时间）。
      final history = (historyByEntry[entry.id]?.toList() ??
          <PasswordHistoryItem>[])
        ..sort((a, b) => a.changedAt.compareTo(b.changedAt));
      for (final item in history) {
        final snapshot = KdbxEntry.copyFrom(kdbxEntry, kdbxEntry.uuid);
        snapshot.fields[KdbxFieldKeys.password] = KdbxTextField.fromText(
          text: item.password,
          protected: true,
        );
        snapshot.times = KdbxTimes.fromTime(
          DateTime.fromMillisecondsSinceEpoch(item.changedAt, isUtc: true),
        );
        kdbxEntry.history.add(snapshot);
      }
    }

    final bytes = await db.save();
    return Uint8List.fromList(bytes);
  }

  void _fillFields(KdbxEntry kdbxEntry, AccountEntry entry) {
    kdbxEntry.fields[KdbxFieldKeys.title] = KdbxTextField.fromText(
      text: entry.name,
    );
    kdbxEntry.fields[KdbxFieldKeys.userName] = KdbxTextField.fromText(
      text: entry.account,
    );
    kdbxEntry.fields[KdbxFieldKeys.password] = KdbxTextField.fromText(
      text: entry.password,
      protected: true,
    );
    kdbxEntry.fields[KdbxFieldKeys.notes] = KdbxTextField.fromText(
      text: entry.note,
    );
    if (entry.hasTotp) {
      kdbxEntry.fields[KdbxFieldKeys.otp] = KdbxTextField.fromText(
        text: encodeOtpUri(entry),
        protected: true,
      );
    }
  }

  /// 标签 → KDBX Tags；favorite 变通映射为保留标签「收藏」（ADR 0011）。
  void _fillTags(
    KdbxEntry kdbxEntry,
    AccountEntry entry,
    Map<String, String> tagNameById,
  ) {
    final names = entry.tagIds
        .map((id) => tagNameById[id])
        .whereType<String>()
        .toSet();
    if (entry.favorite) {
      names.add(favoriteTagName);
    }
    if (names.isNotEmpty) {
      kdbxEntry.tags = names.toList();
    }
  }

  void _fillTimes(KdbxEntry kdbxEntry, AccountEntry entry) {
    final times = KdbxTimes();
    times.creation = KdbxTime(
      DateTime.fromMillisecondsSinceEpoch(entry.createdAt, isUtc: true),
    );
    times.modification = KdbxTime(
      DateTime.fromMillisecondsSinceEpoch(entry.updatedAt, isUtc: true),
    );
    kdbxEntry.times = times;
  }
}
