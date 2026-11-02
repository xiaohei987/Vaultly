/// Vaultly 核心数据模型（契约：docs/spec/interfaces/0001-账号条目数据模型.md）。
///
/// 模型为纯值对象，存储层（vault_store）负责序列化；敏感字段
/// （password / totpSecret / 历史密码）由 SQLCipher 换成的全库加密承担
/// 机密性，UI 呈现需解锁态且默认遮蔽。
library;

/// 账号条目。
class AccountEntry {
  const AccountEntry({
    required this.id,
    required this.categoryId,
    required this.name,
    this.account = '',
    this.password = '',
    this.totpSecret = '',
    this.totpAlgorithm = TotpAlgorithm.sha1,
    this.totpDigits = 6,
    this.totpPeriod = 30,
    this.note = '',
    this.icon = '',
    this.color = '',
    this.favorite = false,
    required this.createdAt,
    required this.updatedAt,
    this.deletedAt,
    this.tagIds = const [],
  });

  final String id;
  final String categoryId;
  final String name;
  final String account;
  final String password;
  final String totpSecret;
  final TotpAlgorithm totpAlgorithm;
  final int totpDigits;
  final int totpPeriod;
  final String note;
  final String icon;
  final String color;
  final bool favorite;
  final int createdAt;
  final int updatedAt;

  /// 非 null 表示已进入回收站（软删除）。
  final int? deletedAt;

  /// 关联标签 id 列表。
  final List<String> tagIds;

  bool get hasTotp => totpSecret.isNotEmpty;

  AccountEntry copyWith({
    String? categoryId,
    String? name,
    String? account,
    String? password,
    String? totpSecret,
    TotpAlgorithm? totpAlgorithm,
    int? totpDigits,
    int? totpPeriod,
    String? note,
    String? icon,
    String? color,
    bool? favorite,
    int? updatedAt,
    int? deletedAt,
    bool clearDeletedAt = false,
    List<String>? tagIds,
  }) {
    return AccountEntry(
      id: id,
      categoryId: categoryId ?? this.categoryId,
      name: name ?? this.name,
      account: account ?? this.account,
      password: password ?? this.password,
      totpSecret: totpSecret ?? this.totpSecret,
      totpAlgorithm: totpAlgorithm ?? this.totpAlgorithm,
      totpDigits: totpDigits ?? this.totpDigits,
      totpPeriod: totpPeriod ?? this.totpPeriod,
      note: note ?? this.note,
      icon: icon ?? this.icon,
      color: color ?? this.color,
      favorite: favorite ?? this.favorite,
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      deletedAt: clearDeletedAt ? null : (deletedAt ?? this.deletedAt),
      tagIds: tagIds ?? this.tagIds,
    );
  }

  Map<String, Object?> toJson() => {
        'id': id,
        'categoryId': categoryId,
        'name': name,
        'account': account,
        'password': password,
        'totpSecret': totpSecret,
        'totpAlgorithm': totpAlgorithm.name,
        'totpDigits': totpDigits,
        'totpPeriod': totpPeriod,
        'note': note,
        'icon': icon,
        'color': color,
        'favorite': favorite,
        'createdAt': createdAt,
        'updatedAt': updatedAt,
        'deletedAt': deletedAt,
        'tagIds': tagIds,
      };

  static AccountEntry fromJson(Map<String, Object?> json) {
    return AccountEntry(
      id: json['id']! as String,
      categoryId: json['categoryId']! as String,
      name: json['name']! as String,
      account: (json['account'] ?? '') as String,
      password: (json['password'] ?? '') as String,
      totpSecret: (json['totpSecret'] ?? '') as String,
      totpAlgorithm: TotpAlgorithm.values.firstWhere(
        (a) => a.name == json['totpAlgorithm'],
        orElse: () => TotpAlgorithm.sha1,
      ),
      totpDigits: (json['totpDigits'] ?? 6) as int,
      totpPeriod: (json['totpPeriod'] ?? 30) as int,
      note: (json['note'] ?? '') as String,
      icon: (json['icon'] ?? '') as String,
      color: (json['color'] ?? '') as String,
      favorite: (json['favorite'] ?? false) as bool,
      createdAt: json['createdAt']! as int,
      updatedAt: json['updatedAt']! as int,
      deletedAt: json['deletedAt'] as int?,
      tagIds: ((json['tagIds'] ?? const []) as List).cast<String>(),
    );
  }
}

/// 密码历史（被替换的旧密码，保留最近 N 条）。
class PasswordHistoryItem {
  const PasswordHistoryItem({
    required this.id,
    required this.entryId,
    required this.password,
    required this.changedAt,
  });

  final String id;
  final String entryId;
  final String password;
  final int changedAt;

  Map<String, Object?> toJson() => {
        'id': id,
        'entryId': entryId,
        'password': password,
        'changedAt': changedAt,
      };

  static PasswordHistoryItem fromJson(Map<String, Object?> json) {
    return PasswordHistoryItem(
      id: json['id']! as String,
      entryId: json['entryId']! as String,
      password: json['password']! as String,
      changedAt: json['changedAt']! as int,
    );
  }
}

/// 分类。预置分类（builtIn）为「账号类型」（AI 助手 / 社交媒体 / …，见
/// [BuiltInCategories]），不可删除；用户自建分类可删除。
class Category {
  const Category({
    required this.id,
    required this.name,
    required this.sortOrder,
    required this.builtIn,
  });

  final String id;
  final String name;
  final int sortOrder;
  final bool builtIn;

  Category copyWith({String? name, int? sortOrder, bool? builtIn}) {
    return Category(
      id: id,
      name: name ?? this.name,
      sortOrder: sortOrder ?? this.sortOrder,
      builtIn: builtIn ?? this.builtIn,
    );
  }

  Map<String, Object?> toJson() => {
        'id': id,
        'name': name,
        'sortOrder': sortOrder,
        'builtIn': builtIn,
      };

  static Category fromJson(Map<String, Object?> json) {
    return Category(
      id: json['id']! as String,
      name: json['name']! as String,
      sortOrder: json['sortOrder']! as int,
      builtIn: (json['builtIn'] ?? false) as bool,
    );
  }
}

/// 标签（与条目多对多）。
class Tag {
  const Tag({required this.id, required this.name});

  final String id;
  final String name;

  Map<String, Object?> toJson() => {'id': id, 'name': name};

  static Tag fromJson(Map<String, Object?> json) {
    return Tag(id: json['id']! as String, name: json['name']! as String);
  }
}

/// 预置分类名（interfaces/0001）：账号「类型」体系 + 导入。
///
/// 历史版本曾以品牌（Apple / Google / ChatGPT）作为预置分类；自本版本起
/// 预置分类改为类型，旧品牌分类在库加载时自动降级为普通分类（可删除），
/// 见 `ensureBuiltInCategories`。品牌本身由条目 `icon` 字段引用
/// `BrandCatalog`（lib/core/brands.dart），与分类解耦。
class BuiltInCategories {
  static const List<String> names = [
    'AI 助手',
    '社交媒体',
    '邮箱',
    '购物',
    '支付金融',
    '游戏',
    '影音娱乐',
    '云存储',
    '开发工具',
    '运营商',
    '生活服务',
    '其他',
    '导入',
  ];
  static const String importCategoryName = '导入';
}

/// TOTP HMAC 算法（interfaces/0001：SHA1 默认 / SHA256 / SHA512）。
enum TotpAlgorithm { sha1, sha256, sha512 }
