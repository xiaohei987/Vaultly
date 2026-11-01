/// 列表过滤条件（契约：interfaces/0001 `watchEntries({filter})`）。
///
/// filter 支持分类 / 标签 / 收藏 / 回收站 / 关键字搜索（名称、账号、平台、备注）。
class EntryFilter {
  const EntryFilter({
    this.categoryId,
    this.tagId,
    this.favoritesOnly = false,
    this.trash = false,
    this.keyword = '',
  });

  final String? categoryId;
  final String? tagId;
  final bool favoritesOnly;
  final bool trash;
  final String keyword;

  EntryFilter copyWith({
    String? categoryId,
    bool clearCategory = false,
    String? tagId,
    bool clearTag = false,
    bool? favoritesOnly,
    bool? trash,
    String? keyword,
  }) {
    return EntryFilter(
      categoryId: clearCategory ? null : (categoryId ?? this.categoryId),
      tagId: clearTag ? null : (tagId ?? this.tagId),
      favoritesOnly: favoritesOnly ?? this.favoritesOnly,
      trash: trash ?? this.trash,
      keyword: keyword ?? this.keyword,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is EntryFilter &&
      other.categoryId == categoryId &&
      other.tagId == tagId &&
      other.favoritesOnly == favoritesOnly &&
      other.trash == trash &&
      other.keyword == keyword;

  @override
  int get hashCode =>
      Object.hash(categoryId, tagId, favoritesOnly, trash, keyword);
}
