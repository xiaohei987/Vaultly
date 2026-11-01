import 'dart:convert';

import '../models/vault_models.dart';

/// 备份快照（契约：docs/spec/interfaces/0001 的备份快照 JSON 结构）。
///
/// 时间为 ISO 8601 字符串；条目通过分类名 / 标签名引用，
/// 快照自包含分类与标签注册表，凭主密码可在任意设备恢复（features/0002）。
class BackupSnapshot {
  const BackupSnapshot({
    required this.version,
    required this.exportedAt,
    required this.entries,
    required this.categories,
    required this.tags,
  });

  static const int currentVersion = 1;

  final int version;
  final DateTime exportedAt;
  final List<SnapshotEntry> entries;
  final List<String> categories;
  final List<String> tags;

  Map<String, Object?> toJson() => {
        'version': version,
        'exportedAt': exportedAt.toIso8601String(),
        'categories': categories,
        'tags': tags,
        'entries': entries.map((e) => e.toJson()).toList(),
      };

  String encode() => jsonEncode(toJson());

  static BackupSnapshot decode(String source) {
    final json = jsonDecode(source);
    if (json is! Map<String, Object?>) {
      throw const SnapshotFormatException('备份内容格式无效');
    }
    return fromJson(json);
  }

  static BackupSnapshot fromJson(Map<String, Object?> json) {
    final version = json['version'];
    if (version is! int || version > currentVersion) {
      throw const SnapshotFormatException('不支持的备份格式版本');
    }
    final categoryList = ((json['categories'] ?? const []) as List).cast<String>();
    final tagList = ((json['tags'] ?? const []) as List).cast<String>();
    final entries = ((json['entries'] ?? const []) as List)
        .map((e) => SnapshotEntry.fromJson(e as Map<String, Object?>))
        .toList();
    return BackupSnapshot(
      version: version,
      exportedAt: DateTime.tryParse(json['exportedAt'] as String? ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0),
      entries: entries,
      categories: categoryList,
      tags: tagList,
    );
  }

  /// 从当前库状态构造快照。
  static BackupSnapshot fromState({
    required List<AccountEntry> entries,
    required List<Category> categoryList,
    required List<Tag> tagList,
    required List<PasswordHistoryItem> history,
  }) {
    final categoryName = {for (final c in categoryList) c.id: c.name};
    final tagName = {for (final t in tagList) t.id: t.name};
    final snapshotEntries = entries.map((e) {
      return SnapshotEntry(
        id: e.id,
        category: categoryName[e.categoryId] ?? BuiltInCategories.names.first,
        name: e.name,
        account: e.account,
        password: e.password,
        totp: e.hasTotp
            ? SnapshotTotp(
                secret: e.totpSecret,
                algorithm: e.totpAlgorithm.name,
                digits: e.totpDigits,
                period: e.totpPeriod,
              )
            : null,
        note: e.note,
        tags: e.tagIds.map((t) => tagName[t] ?? '').where((s) => s.isNotEmpty).toList(),
        favorite: e.favorite,
        icon: e.icon,
        color: e.color,
        createdAt: DateTime.fromMillisecondsSinceEpoch(e.createdAt).toUtc(),
        updatedAt: DateTime.fromMillisecondsSinceEpoch(e.updatedAt).toUtc(),
        deletedAt: e.deletedAt == null
            ? null
            : DateTime.fromMillisecondsSinceEpoch(e.deletedAt!).toUtc(),
        history: history
            .where((h) => h.entryId == e.id)
            .map((h) => SnapshotHistoryItem(
                  password: h.password,
                  changedAt: DateTime.fromMillisecondsSinceEpoch(h.changedAt).toUtc(),
                ))
            .toList(),
      );
    }).toList();
    return BackupSnapshot(
      version: currentVersion,
      exportedAt: DateTime.now().toUtc(),
      entries: snapshotEntries,
      categories: categoryList.map((c) => c.name).toList(),
      tags: tagList.map((t) => t.name).toList(),
    );
  }
}

/// 快照中的条目。
class SnapshotEntry {
  const SnapshotEntry({
    required this.id,
    required this.category,
    required this.name,
    required this.account,
    required this.password,
    required this.totp,
    required this.note,
    required this.tags,
    required this.favorite,
    required this.icon,
    required this.color,
    required this.createdAt,
    required this.updatedAt,
    required this.deletedAt,
    required this.history,
  });

  final String id;
  final String category;
  final String name;
  final String account;
  final String password;
  final SnapshotTotp? totp;
  final String note;
  final List<String> tags;
  final bool favorite;
  final String icon;
  final String color;
  final DateTime createdAt;
  final DateTime updatedAt;
  final DateTime? deletedAt;
  final List<SnapshotHistoryItem> history;

  Map<String, Object?> toJson() => {
        'id': id,
        'category': category,
        'name': name,
        'account': account,
        'password': password,
        'totp': totp?.toJson(),
        'note': note,
        'tags': tags,
        'favorite': favorite,
        'icon': icon,
        'color': color,
        'created_at': createdAt.toIso8601String(),
        'updated_at': updatedAt.toIso8601String(),
        'deleted_at': deletedAt?.toIso8601String(),
        'history': history.map((h) => h.toJson()).toList(),
      };

  static SnapshotEntry fromJson(Map<String, Object?> json) {
    return SnapshotEntry(
      id: json['id'] as String? ?? '',
      category: json['category'] as String? ?? BuiltInCategories.names.first,
      name: json['name'] as String? ?? '',
      account: json['account'] as String? ?? '',
      password: json['password'] as String? ?? '',
      totp: json['totp'] == null
          ? null
          : SnapshotTotp.fromJson(json['totp']! as Map<String, Object?>),
      note: json['note'] as String? ?? '',
      tags: ((json['tags'] ?? const []) as List).cast<String>(),
      favorite: (json['favorite'] ?? false) as bool,
      icon: json['icon'] as String? ?? '',
      color: json['color'] as String? ?? '',
      createdAt: DateTime.tryParse(json['created_at'] as String? ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0),
      updatedAt: DateTime.tryParse(json['updated_at'] as String? ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0),
      deletedAt: json['deleted_at'] == null
          ? null
          : DateTime.tryParse(json['deleted_at']! as String),
      history: ((json['history'] ?? const []) as List)
          .map((h) => SnapshotHistoryItem.fromJson(h as Map<String, Object?>))
          .toList(),
    );
  }
}

class SnapshotTotp {
  const SnapshotTotp({
    required this.secret,
    required this.algorithm,
    required this.digits,
    required this.period,
  });

  final String secret;
  final String algorithm;
  final int digits;
  final int period;

  Map<String, Object?> toJson() => {
        'secret': secret,
        'algorithm': algorithm,
        'digits': digits,
        'period': period,
      };

  static SnapshotTotp fromJson(Map<String, Object?> json) => SnapshotTotp(
        secret: json['secret'] as String? ?? '',
        algorithm: json['algorithm'] as String? ?? 'SHA1',
        digits: json['digits'] as int? ?? 6,
        period: json['period'] as int? ?? 30,
      );
}

class SnapshotHistoryItem {
  const SnapshotHistoryItem({required this.password, required this.changedAt});

  final String password;
  final DateTime changedAt;

  Map<String, Object?> toJson() => {
        'password': password,
        'changed_at': changedAt.toIso8601String(),
      };

  static SnapshotHistoryItem fromJson(Map<String, Object?> json) =>
      SnapshotHistoryItem(
        password: json['password'] as String? ?? '',
        changedAt: DateTime.tryParse(json['changed_at'] as String? ?? '') ??
            DateTime.fromMillisecondsSinceEpoch(0),
      );
}

class SnapshotFormatException implements Exception {
  const SnapshotFormatException(this.message);
  final String message;

  @override
  String toString() => message;
}
