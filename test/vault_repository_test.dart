import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:vaultly/models/entry_filter.dart';
import 'package:vaultly/models/lan_sync_models.dart';
import 'package:vaultly/models/vault_models.dart';
import 'package:vaultly/services/vault_repository.dart';
import 'package:vaultly/services/vault_store.dart';

/// VaultRepository 验收（features/0001）：
/// 新增→查看→编辑→删除→回收站恢复→彻底删除、搜索、筛选、收藏置顶、
/// 密码历史（修改密码自动写入 + 保留条数裁剪）。
void main() {
  late Directory tmp;
  late VaultStore store;
  late VaultRepository repo;
  late Uint8List dek;

  Category apple = const Category(id: 'cat-apple', name: 'Apple', sortOrder: 0, builtIn: true);
  Category google = const Category(id: 'cat-google', name: 'Google', sortOrder: 1, builtIn: true);

  Future<AccountEntry> addEntry(
    String name, {
    String account = '',
    String password = '',
    String note = '',
    String categoryId = 'cat-apple',
    bool favorite = false,
    List<String> tagIds = const [],
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final entry = AccountEntry(
      id: 'e-${name.hashCode.toRadixString(16)}',
      categoryId: categoryId,
      name: name,
      account: account,
      password: password,
      note: note,
      favorite: favorite,
      tagIds: tagIds,
      createdAt: now,
      updatedAt: now,
    );
    await repo.upsertEntry(entry);
    return entry;
  }

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('vaultly_repo_test');
    store = VaultStore(file: File('${tmp.path}${Platform.pathSeparator}v.vly'));
    dek = Uint8List.fromList(List<int>.generate(32, (i) => i + 7));
    await store.load(dek);
    store.state.categories.addAll([apple, google]);
    repo = VaultRepository(store: store, passwordHistoryLimit: 3);
    repo.dek = dek;
  });

  tearDown(() {
    repo.dispose();
    tmp.deleteSync(recursive: true);
  });

  test('预置分类：账号类型体系 + 导入', () {
    // 新库初始化时由 VaultState.initial 写入；此处直接断言常量契约。
    expect(BuiltInCategories.names, [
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
    ]);
  });

  group('预置分类迁移（ensureBuiltInCategories）', () {
    test('旧版品牌分类库平滑升级：补齐类型、降级旧预置、幂等', () async {
      // 手工把库状态改写为旧版形状（品牌预置分类 + 引用条目）后落盘。
      await store.mutate(dek, (s) {
        s.categories
          ..clear()
          ..addAll(const [
            Category(id: 'cat-a', name: 'Apple', sortOrder: 0, builtIn: true),
            Category(id: 'cat-g', name: 'Google', sortOrder: 1, builtIn: true),
            Category(id: 'cat-c', name: 'ChatGPT', sortOrder: 2, builtIn: true),
            Category(id: 'cat-i', name: '导入', sortOrder: 3, builtIn: true),
          ]);
        s.entries.add(const AccountEntry(
          id: 'e1',
          categoryId: 'cat-a',
          name: '旧条目',
          createdAt: 1,
          updatedAt: 1,
        ));
      });

      // 重新加载：load 内触发迁移。
      final store2 = VaultStore(file: store.file);
      await store2.load(dek);
      final names = store2.state.categories.map((c) => c.name).toSet();
      expect(names, containsAll(BuiltInCategories.names), reason: '补齐全部类型分类');
      expect(names, containsAll(['Apple', 'Google', 'ChatGPT']), reason: '旧分类保留');
      expect(
        store2.state.categories.firstWhere((c) => c.name == 'Apple').builtIn,
        isFalse,
        reason: '退出预置清单的旧分类降级为可删除',
      );
      expect(
        store2.state.categories.firstWhere((c) => c.name == '导入').builtIn,
        isTrue,
      );
      // 条目引用的分类仍可解析。
      expect(store2.state.categoryById('cat-a'), isNotNull);

      // 幂等：再次加载分类数量不变。
      final store3 = VaultStore(file: store.file);
      await store3.load(dek);
      expect(store3.state.categories.length, store2.state.categories.length);
      expect(
        store3.state.categories.map((c) => c.builtIn),
        contains(isFalse),
      );
    });

    test('VaultState.initial 含全部预置类型且 builtIn 为真', () {
      final state = VaultState.initial();
      expect(
        state.categories.map((c) => c.name),
        BuiltInCategories.names,
      );
      expect(state.categories.every((c) => c.builtIn), isTrue);
    });
  });

  test('新增→查看→编辑，修改密码自动写入历史并裁剪到 3 条', () async {
    final entry = await addEntry('Gmail', account: 'me@example.com', password: 'p1');
    expect(repo.entryById(entry.id)!.name, 'Gmail');

    // 修改密码 → 历史记录 p1。
    await repo.upsertEntry(entry.copyWith(password: 'p2'), previous: entry);
    // 再改两次 → 历史 p2、p1。
    final e2 = repo.entryById(entry.id)!;
    await repo.upsertEntry(e2.copyWith(password: 'p3'), previous: e2);
    final e3 = repo.entryById(entry.id)!;
    await repo.upsertEntry(e3.copyWith(password: 'p4'), previous: e3);

    final history = repo.historyFor(entry.id);
    expect(history.map((h) => h.password), ['p3', 'p2', 'p1']);

    // 第 4 次修改 → 最旧的 p1 被裁剪（保留 3 条）。
    final e4 = repo.entryById(entry.id)!;
    await repo.upsertEntry(e4.copyWith(password: 'p5'), previous: e4);
    expect(repo.historyFor(entry.id).map((h) => h.password), ['p4', 'p3', 'p2']);

    // 相同密码不写历史。
    final e5 = repo.entryById(entry.id)!;
    await repo.upsertEntry(e5.copyWith(password: 'p5'), previous: e5);
    expect(repo.historyFor(entry.id).length, 3);
  });

  test('删除进回收站 → 恢复 → 彻底删除（级联历史）', () async {
    final entry = await addEntry('ChatGPT', password: 'pw');
    await repo.upsertEntry(entry.copyWith(password: 'pw2'), previous: entry);
    expect(repo.historyFor(entry.id), isNotEmpty);

    await repo.delete(entry.id);
    expect(repo.filteredEntries(const EntryFilter()), everyElement(isNot(entry.id)));
    expect(
      repo.filteredEntries(const EntryFilter(trash: true)).map((e) => e.id),
      contains(entry.id),
    );

    await repo.restore(entry.id);
    expect(
      repo.filteredEntries(const EntryFilter()).map((e) => e.id),
      contains(entry.id),
    );

    await repo.delete(entry.id);
    await repo.purge(entry.id);
    expect(repo.entryById(entry.id), isNull);
    expect(repo.historyFor(entry.id), isEmpty, reason: '彻底删除级联删除历史');
  });

  test('搜索命中名称、账号、平台（分类）、备注', () async {
    await addEntry('Gmail 主号', account: 'me@example.com', note: '重要账号');
    await addEntry('icloud', account: 'apple@me.com', categoryId: 'cat-apple');
    await addEntry('ChatGPT', categoryId: 'cat-google', note: 'api key 在备注里');

    List<String> search(String kw) => repo
        .filteredEntries(EntryFilter(keyword: kw))
        .map((e) => e.name)
        .toList();

    expect(search('gmail'), contains('Gmail 主号'));
    expect(search('apple@me.com'), contains('icloud'));
    expect(search('apple'), contains('icloud'), reason: '分类名可命中');
    expect(search('api key'), contains('ChatGPT'), reason: '备注可命中');
    expect(search('不存在'), isEmpty);
  });

  test('分类/标签/收藏筛选与收藏置顶', () async {
    await repo.createTag('常用');
    final tagId = repo.snapshot.tags.single.id;
    final a = await addEntry('A1', categoryId: 'cat-apple', favorite: true, tagIds: [tagId]);
    await addEntry('B1', categoryId: 'cat-google');
    final c = await addEntry('A2', categoryId: 'cat-apple');

    // 收藏筛选。
    expect(
      repo.filteredEntries(const EntryFilter(favoritesOnly: true)).map((e) => e.id),
      [a.id],
    );
    // 分类筛选。
    expect(
      repo.filteredEntries(const EntryFilter(categoryId: 'cat-apple')).map((e) => e.id),
      containsAll([a.id, c.id]),
    );
    // 标签筛选。
    expect(
      repo.filteredEntries(EntryFilter(tagId: tagId)).map((e) => e.id),
      [a.id],
    );
    // 收藏置顶（默认列表）。
    expect(repo.filteredEntries(const EntryFilter()).first.id, a.id);
  });

  test('重复检测：账号 + 名称（忽略大小写与空白）', () async {
    await addEntry('Gmail', account: 'Me@Example.com');
    expect(repo.findDuplicates(name: 'gmail', account: 'me@example.com'), hasLength(1));
    expect(repo.findDuplicates(name: 'Gmail', account: ''), hasLength(1));
    expect(repo.findDuplicates(name: '其他', account: 'x@y.com'), isEmpty);
  });

  test('分类管理：预置不可删、有条目不可删、重名拒绝', () async {
    final custom = await repo.createCategory('开发');
    expect(() => repo.deleteCategory(apple.id), throwsStateError);
    await addEntry('X', categoryId: custom.id);
    expect(() => repo.deleteCategory(custom.id), throwsStateError);
    expect(() => repo.createCategory('Apple'), throwsStateError);
  });

  test('标签删除同步移除条目关联', () async {
    final tag = await repo.createTag('work');
    final entry = await addEntry('E', tagIds: [tag.id]);
    await repo.deleteTag(tag.id);
    expect(repo.entryById(entry.id)!.tagIds, isEmpty);
  });

  test('流式更新：upsert 后快照可见', () async {
    // 广播流不缓冲事件，必须先订阅再触发变更。
    final received = <VaultSnapshot>[];
    final sub = repo.stream.listen(received.add);
    await addEntry('stream-entry');
    await pumpEventQueue();
    await sub.cancel();
    expect(received, isNotEmpty, reason: 'upsert 后应广播新快照');
    expect(
      received.last.entries.map((e) => e.name),
      contains('stream-entry'),
    );
    expect(
      received.last.categories.map((c) => c.name),
      containsAll(['Apple', 'Google']),
    );
  });

  test('局域网同步库密码凭据：随库落盘、重载可读、置空即清除（changes/0027）',
      () async {
    expect(repo.lanSyncPassword, isNull);
    await repo.setLanSyncPassword('sync-lib-pw');
    expect(repo.lanSyncPassword, 'sync-lib-pw');

    // 模拟重启：以同 DEK 从磁盘重新加载库文件。
    final reloaded = VaultStore(file: store.file);
    await reloaded.load(dek);
    final reloadedRepo =
        VaultRepository(store: reloaded, passwordHistoryLimit: 3);
    reloadedRepo.dek = dek;
    expect(reloadedRepo.lanSyncPassword, 'sync-lib-pw');

    // 置空（手动关闭 / 自愈）同样落盘。
    await reloadedRepo.setLanSyncPassword(null);
    expect(reloadedRepo.lanSyncPassword, isNull);
    final again = VaultStore(file: store.file);
    await again.load(dek);
    expect(again.state.lanSyncPassword, isNull);
  });

  test('局域网同步会话令牌：随库落盘、重载可读、置空即清除（changes/0028）',
      () async {
    expect(repo.lanSyncToken, isNull);
    expect(repo.lanSyncDownloadToken, isNull);
    await repo.setLanSyncTokens(token: 't' * 32, downloadToken: 'd' * 32);
    expect(repo.lanSyncToken, 't' * 32);
    expect(repo.lanSyncDownloadToken, 'd' * 32);

    // 模拟重启：以同 DEK 从磁盘重新加载库文件。
    final reloaded = VaultStore(file: store.file);
    await reloaded.load(dek);
    final reloadedRepo =
        VaultRepository(store: reloaded, passwordHistoryLimit: 3);
    reloadedRepo.dek = dek;
    expect(reloadedRepo.lanSyncToken, 't' * 32);
    expect(reloadedRepo.lanSyncDownloadToken, 'd' * 32);

    // 置空（修改库密码轮换）同样落盘。
    await reloadedRepo.setLanSyncTokens(token: null, downloadToken: null);
    final cleared = VaultStore(file: store.file);
    await cleared.load(dek);
    expect(cleared.state.lanSyncToken, isNull);
    expect(cleared.state.lanSyncDownloadToken, isNull);
  });
  test('恢复备份替换库时清除旧冲突上传', () async {
    await repo.savePendingLanSyncUpload(const PendingLanSyncUpload(
        id: 'old', content: 'ciphertext', createdAt: 1));
    await repo.replaceAll(VaultState.initial());
    expect(repo.pendingLanSyncUploads, isEmpty);
    final reloaded = VaultStore(file: store.file);
    await reloaded.load(dek);
    expect(reloaded.state.pendingLanSyncUploads, isEmpty);
  });

}
