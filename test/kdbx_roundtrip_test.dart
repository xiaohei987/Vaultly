import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kpasslib/kpasslib.dart';
import 'package:vaultly/core/brands.dart';
import 'package:vaultly/models/vault_models.dart';
import 'package:vaultly/services/keepass/brand_icon_codec.dart';
import 'package:vaultly/services/keepass/kdbx_export_service.dart';
import 'package:vaultly/services/keepass/kdbx_field_map.dart';
import 'package:vaultly/services/keepass/kdbx_import_service.dart';
import 'package:vaultly/services/vault_repository.dart';
import 'package:vaultly/services/vault_store.dart';

/// KDBX 双向互操作验收（features/0007 / ADR 0011）：
/// - 无库密码不可解密：密码错误导入失败且现有库数据不变；
/// - 往返不产生重复条目（UUID 稳定映射）+ 字段级等价；
/// - 合并以条目修改时间为准：旧版本不覆盖新修改；
/// - 品牌图标哈希往返精确恢复；外来图标回退默认不报错；
/// - 回收站条目不导出；密码历史并入并按保留上限截断；
/// - 删除对账（changes/0034）：传入缺失 id 软删进回收站；手动导入不删。
void main() {
  // 注入确定性假渲染器：slug → 固定字节（只当不透明字节参与哈希，
  // 不要求真 PNG；真实渲染链路由 brand_icon_codec_test 覆盖）。
  final fakeRasterizer = _FakeRasterizer();
  KdbxExportService exportService() =>
      KdbxExportService(brandCodec: BrandIconCodec(rasterizer: fakeRasterizer));
  KdbxImportService importService() =>
      KdbxImportService(brandCodec: BrandIconCodec(rasterizer: fakeRasterizer));

  const libPassword = 'lib-pass-123456';

  late Directory tmp;
  late VaultStore store;
  late VaultRepository repo;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('vaultly_kdbx_test');
    store = VaultStore(file: File('${tmp.path}${Platform.pathSeparator}v.vly'));
    final dek = Uint8List.fromList(List<int>.generate(32, (i) => i + 3));
    await store.load(dek);
    store.state.categories.addAll(const [
      Category(id: 'cat-social', name: '社交媒体', sortOrder: 0, builtIn: true),
      Category(id: 'cat-custom', name: '自建分类', sortOrder: 1, builtIn: false),
    ]);
    store.state.tags.addAll(const [
      Tag(id: 'tag-work', name: '工作'),
    ]);
    store.state.entries.addAll([
      const AccountEntry(
        id: '11111111-2222-4333-8444-555555555555',
        categoryId: 'cat-social',
        name: '微博',
        account: 'user@weibo.com',
        password: 'pw-weibo-old',
        totpSecret: 'JBSWY3DPEHPK3PXP',
        totpAlgorithm: TotpAlgorithm.sha1,
        totpDigits: 6,
        totpPeriod: 30,
        note: '备注一',
        icon: 'sinaweibo',
        color: '#FF0000',
        favorite: true,
        createdAt: 1700000000000,
        updatedAt: 1700000100000,
        tagIds: ['tag-work'],
      ),
      const AccountEntry(
        id: 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee',
        categoryId: 'cat-custom',
        name: '内网平台',
        account: 'ops',
        password: 'pw-intra',
        note: '',
        icon: '',
        createdAt: 1700000000000,
        updatedAt: 1700000200000,
      ),
    ]);
    store.state.passwordHistory.addAll([
      const PasswordHistoryItem(
        id: 'h1',
        entryId: '11111111-2222-4333-8444-555555555555',
        password: 'pw-weibo-oldest',
        changedAt: 1700000050000,
      ),
    ]);
    repo = VaultRepository(store: store, passwordHistoryLimit: 2);
    repo.dek = dek;
  });

  tearDown(() {
    repo.dispose();
    tmp.deleteSync(recursive: true);
  });

  /// 目标库条目（weibo）的期望形态。
  void expectWeiboEntry(AccountEntry e) {
    expect(e.name, '微博');
    expect(e.account, 'user@weibo.com');
    expect(e.password, 'pw-weibo-old');
    expect(e.totpSecret, 'JBSWY3DPEHPK3PXP');
    expect(e.totpAlgorithm, TotpAlgorithm.sha1);
    expect(e.totpDigits, 6);
    expect(e.totpPeriod, 30);
    expect(e.note, '备注一');
    expect(e.icon, 'sinaweibo');
    expect(e.favorite, isTrue);
    expect(e.deletedAt, isNull);
  }

  Future<Uint8List> exportCurrent() async {
    return exportService().exportKdbx(
      data: repo.allData(),
      libraryPassword: libPassword,
    );
  }

  test('导出字节可被 KDBX 解析（Argon2id KDF，KDBX 4）', () async {
    final bytes = await exportCurrent();
    expect(bytes.length, greaterThan(0));
    // KDBX 魔数（sig1 = 0x9AA2D903 小端存储）。
    expect(bytes.sublist(0, 4), [0x03, 0xD9, 0xA2, 0x9A]);
    final data = await importService().parse(bytes, libPassword);
    expect(data.entryCount, 2);
  });

  test('无库密码不可解密：密码错误导入失败且现有库数据不变', () async {
    final bytes = await exportCurrent();
    final fileBefore = store.file.readAsBytesSync();
    final snapshotBefore = repo.snapshot.entries.map((e) => e.id).toList();

    await expectLater(
      importService().parse(bytes, 'wrong-password'),
      throwsA(isA<KdbxImportException>()),
    );
    expect(store.file.readAsBytesSync(), fileBefore,
        reason: '解析校验先于任何写入：库文件字节不变');
    expect(repo.snapshot.entries.map((e) => e.id).toList(), snapshotBefore);
  });

  test('损坏文件导入失败且不触碰库', () async {
    final fileBefore = store.file.readAsBytesSync();
    expect(
      () async => importService().parse(
        Uint8List.fromList([1, 2, 3, 4, 5]),
        libPassword,
      ),
      throwsA(isA<KdbxImportException>()),
    );
    await Future<void>.delayed(Duration.zero);
    expect(store.file.readAsBytesSync(), fileBefore);
  });

  test('往返：字段级等价（含 TOTP / 标签 / 收藏 / 品牌 / 分类映射）', () async {
    final bytes = await exportCurrent();
    final data = await importService().parse(bytes, libPassword);

    expect(data.entryCount, 2);
    final weibo =
        data.entries.firstWhere((e) => e.entry.name == '微博');
    expectWeiboEntry(weibo.entry);
    expect(weibo.entry.id, '11111111-2222-4333-8444-555555555555');
    // 分类按名映射回「社交媒体」。
    expect(weibo.categoryName, '社交媒体');
    // 标签按名映射（favorite 以保留标签「收藏」表达，不进 tagNames）。
    expect(weibo.tagNames, ['工作']);
    // 品牌 icon 经哈希反查恢复。
    expect(weibo.entry.icon, 'sinaweibo');

    final intra =
        data.entries.firstWhere((e) => e.entry.name == '内网平台');
    expect(intra.categoryName, '自建分类');
    expect(intra.entry.icon, '');

    // 密码历史随 Entry History 往返。
    expect(weibo.history.map((h) => h.password), ['pw-weibo-oldest']);
  });

  test('往返合并进空库：无重复条目，分类标签按名去重建', () async {
    final bytes = await exportCurrent();
    final data = await importService().parse(bytes, libPassword);

    // 新建空库接收。
    final tmp2 = Directory.systemTemp.createTempSync('vaultly_kdbx_recv');
    try {
      final store2 =
          VaultStore(file: File('${tmp2.path}${Platform.pathSeparator}v.vly'));
      final dek2 = Uint8List.fromList(List<int>.generate(32, (i) => i + 9));
      await store2.load(dek2);
      final repo2 = VaultRepository(store: store2, passwordHistoryLimit: 2);
      repo2.dek = dek2;

      final result =
          await importService().mergeInto(data: data, repo: repo2);
      expect(result.added, 2);
      expect(result.updated, 0);

      // 再次合并同一份内容：UUID 已存在且修改时间相同 → 不新增不覆盖。
      final data2 = await importService().parse(bytes, libPassword);
      final result2 =
          await importService().mergeInto(data: data2, repo: repo2);
      expect(result2.added, 0);
      expect(repo2.store.state.entries.length, 2);
      final weibo = repo2.store.state.entries
          .firstWhere((e) => e.name == '微博');
      expectWeiboEntry(weibo);
      // 密码历史并入（已有 1 条 + 导入 1 条去重 → 仍 1 条）。
      expect(
        repo2.store.state.passwordHistory
            .where((h) => h.entryId == weibo.id)
            .length,
        1,
      );
      await repo2.dispose();
      store2.lock();
    } finally {
      tmp2.deleteSync(recursive: true);
    }
  });

  test('合并以修改时间取新：旧版本不覆盖新修改，新版本字段级更新', () async {
    // 第一轮：导出 → 合并进库（同一库再收自己的导出 = 幂等基线）。
    final bytes1 = await exportCurrent();
    final data1 = await importService().parse(bytes1, libPassword);
    await importService().mergeInto(data: data1, repo: repo);

    // 第二轮：外部编辑——把 weibo 条目改成更新的字段并抬高修改时间。
    final newer = repo.store.state.entries
        .firstWhere((e) => e.name == '微博')
        .copyWith(
          password: 'pw-weibo-new',
          note: '备注二',
          updatedAt: 1800000000000,
        );
    await repo.upsertEntry(newer);

    final bytes2 = await exportService().exportKdbx(
      data: repo.allData(),
      libraryPassword: libPassword,
    );
    final data2 = await importService().parse(bytes2, libPassword);
    final result = await importService().mergeInto(data: data2, repo: repo);
    expect(result.added, 0);
    final weibo = repo.store.state.entries
        .firstWhere((e) => e.name == '微博');
    expect(weibo.password, 'pw-weibo-new');
    expect(weibo.note, '备注二');
    // 历史并入：旧密码进入历史，且按保留上限 2 截断。
    final history = repo.store.state.passwordHistory
        .where((h) => h.entryId == weibo.id)
        .map((h) => h.password)
        .toSet();
    expect(history, contains('pw-weibo-old'));
    expect(history.length, lessThanOrEqualTo(2));

    // 第三轮：把旧版本（bytes1 里的 weibo）再合并进来 → 不覆盖新修改。
    final dataOld = await importService().parse(bytes1, libPassword);
    final resultOld = await importService().mergeInto(data: dataOld, repo: repo);
    expect(resultOld.updated, 0);
    expect(
      repo.store.state.entries.firstWhere((e) => e.name == '微博').password,
      'pw-weibo-new',
      reason: '旧版本不覆盖新修改（ADR 0011 合并语义）',
    );
  });

  test('回收站条目不导出', () async {
    final trash = repo.store.state.entries.firstWhere((e) => e.name == '内网平台');
    await repo.delete(trash.id);
    final bytes = await exportCurrent();
    final data = await importService().parse(bytes, libPassword);
    expect(data.entryCount, 1);
    expect(data.entries.map((e) => e.entry.name), isNot(contains('内网平台')));
  });

  test('KDBX 侧回收站组的条目不导入', () async {
    // 构造：导出后再由 kpasslib 原生移动条目进回收站。
    final bytes = await exportCurrent();
    final db = await openForTest(bytes, libPassword);
    final recycleBin = db.recycleBin;
    final victim = db.root.allEntries.firstWhere((e) =>
        e.fields['Title']?.text == '微博');
    db.move(item: victim, target: recycleBin);
    final movedBytes =
        Uint8List.fromList(await db.save());

    final data = await importService().parse(movedBytes, libPassword);
    expect(data.entries.map((e) => e.entry.name), isNot(contains('微博')));
    expect(data.entryCount, 1);
  });

  test('删除对账：deletedIds 命中的活动条目软删进回收站（changes/0034）', () async {
    final bytes = await exportCurrent();
    final data = await importService().parse(bytes, libPassword);
    expect(data.entryCount, 2);

    final result = await importService().mergeInto(
      data: data,
      repo: repo,
      deletedIds: {'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee'},
    );
    expect(result.deleted, 1);

    // 命中条目软删（进回收站、条目仍在库内可恢复），非物理删除。
    final intra = repo.store.state.entries
        .firstWhere((e) => e.id == 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee');
    expect(intra.deletedAt, isNotNull, reason: '软删进回收站而非物理删除');
    // 其余条目不受影响。
    expectWeiboEntry(
      repo.store.state.entries
          .firstWhere((e) => e.id == '11111111-2222-4333-8444-555555555555'),
    );
  });

  test('删除对账不传（手动导入路径）：缺条目不删库（纯并集语义）', () async {
    final bytes = await exportCurrent();
    final data = await importService().parse(bytes, libPassword);

    // 模拟导入文件只含一部分条目：不传 deletedIds 时绝不删除库内缺失条目。
    final partial = KdbxImportData(
      entries: [data.entries.first],
      groupCount: 1,
      historyCount: 0,
    );
    final result = await importService().mergeInto(data: partial, repo: repo);
    expect(result.deleted, 0);
    expect(repo.store.state.entries.length, 2);
    expect(
      repo.store.state.entries.map((e) => e.deletedAt),
      everyElement(isNull),
    );
  });

  test('删除对账：已在回收站的条目不被重复处理', () async {
    final bytes = await exportCurrent();
    final data = await importService().parse(bytes, libPassword);

    // 先在库内软删，再以同一 id 走删除对账：不应重复计数或改写软删时间。
    await repo.delete('aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee');
    final deletedAtBefore = repo.store.state.entries
        .firstWhere((e) => e.id == 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee')
        .deletedAt;

    final result = await importService().mergeInto(
      data: data,
      repo: repo,
      deletedIds: {'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee'},
    );
    expect(result.deleted, 0);
    expect(
      repo.store.state.entries
          .firstWhere((e) => e.id == 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee')
          .deletedAt,
      deletedAtBefore,
    );
  });

  test('KDBX 墓碑（DeletedObjects）对账：永久删除软删进回收站（验收修正）', () async {
    final bytes = await exportCurrent();
    final db = await openForTest(bytes, libPassword);
    final victim =
        db.root.allEntries.firstWhere((e) => e.fields['Title']?.text == '微博');
    // kpasslib move(target: null) = 永久删除并写墓碑（KeePassium /
    // KeePass 2.x 清空回收站与禁用回收站时的删除形态）。
    db.move(item: victim, target: null);
    final tombstoned = Uint8List.fromList(await db.save());

    final data = await importService().parse(tombstoned, libPassword);
    expect(
      data.deletionTimes,
      contains('11111111-2222-4333-8444-555555555555'),
    );
    // 墓碑时间（当前）晚于条目 updatedAt（2023）→ LWW 删除胜出。
    final result = await importService().mergeInto(
      data: data,
      repo: repo,
      deletionTimes: data.deletionTimes,
    );
    expect(result.deleted, 1);
    expect(
      repo.store.state.entries
          .firstWhere((e) => e.id == '11111111-2222-4333-8444-555555555555')
          .deletedAt,
      isNotNull,
      reason: '墓碑命中的活动条目软删进回收站',
    );
  });

  test('KDBX 墓碑 LWW：Vaultly 侧更新晚于删除操作时不删（验收修正）', () async {
    // 直接改 store 状态把微博条目 updatedAt 抬到未来（upsertEntry 会强制
    // 改写 updatedAt 为当前时间，无法表达「晚于墓碑的更新」）。
    final idx =
        repo.store.state.entries.indexWhere((e) => e.name == '微博');
    repo.store.state.entries[idx] =
        repo.store.state.entries[idx].copyWith(updatedAt: 4102444800000);

    final bytes = await exportCurrent();
    final db = await openForTest(bytes, libPassword);
    final victim =
        db.root.allEntries.firstWhere((e) => e.fields['Title']?.text == '微博');
    db.move(item: victim, target: null);
    final tombstoned = Uint8List.fromList(await db.save());

    final data = await importService().parse(tombstoned, libPassword);
    final result = await importService().mergeInto(
      data: data,
      repo: repo,
      deletionTimes: data.deletionTimes,
    );
    expect(result.deleted, 0, reason: '删除操作不新于条目本身：Vaultly 胜出');
    expect(
      repo.store.state.entries
          .firstWhere((e) => e.name == '微博')
          .deletedAt,
      isNull,
    );
  });

  test('KDBX 回收站条目的位置变更时间进入删除对账数据（验收修正）', () async {
    final bytes = await exportCurrent();
    final db = await openForTest(bytes, libPassword);
    final victim =
        db.root.allEntries.firstWhere((e) => e.fields['Title']?.text == '微博');
    db.move(item: victim, target: db.recycleBin);
    final moved = Uint8List.fromList(await db.save());

    final data = await importService().parse(moved, libPassword);
    expect(
      data.deletionTimes.keys,
      contains('11111111-2222-4333-8444-555555555555'),
    );
    expect(
      data.deletionTimes['11111111-2222-4333-8444-555555555555']!,
      greaterThan(1700000100000),
      reason: '移入回收站的时间（locationChange）晚于条目原修改时间',
    );
  });

  test('墓碑对账优先于活动条目：被复活的条目仍被软删（验收修正）', () async {
    final bytes = await exportCurrent();
    final data = await importService().parse(bytes, libPassword);
    const weiboId = '11111111-2222-4333-8444-555555555555';
    // 同一 PUT 中条目既以活动形态出现（被其他副本复活）又带墓碑：墓碑胜出。
    final result = await importService().mergeInto(
      data: data,
      repo: repo,
      deletionTimes: {weiboId: DateTime.now().millisecondsSinceEpoch},
    );
    expect(result.deleted, 1);
    expect(
      repo.store.state.entries.firstWhere((e) => e.id == weiboId).deletedAt,
      isNotNull,
    );
  });

  test('Vaultly 侧删除导出为 KDBX 墓碑（验收修正）', () async {
    await repo.delete('aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee');
    final bytes = await exportCurrent();
    final db = await openForTest(bytes, libPassword);
    expect(db.deletedObjects, isNotEmpty);
    expect(
      db.deletedObjects.keys.map(vaultlyIdFromUuid),
      contains('aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee'),
      reason: '软删条目导出为 DeletedObjects 墓碑，合并型客户端据此不复活',
    );
    // 活动条目照常导出（墓碑与活动条目共存于墓碑表）。
    final data = await importService().parse(bytes, libPassword);
    expect(data.entries.map((e) => e.entry.name), isNot(contains('内网平台')));
  });

  test('整组移入回收站时使用祖先分组移动时间作为删除证据', () async {
    final bytes = await exportService().exportKdbx(data: repo.allData(), libraryPassword: libPassword);
    final db = await openForTest(bytes, libPassword);
    final group = db.root.allGroups.firstWhere((g) => g.entries.isNotEmpty);
    final victim = group.entries.first;
    final moved = DateTime.utc(2030, 1, 1);
    db.move(item: group, target: db.recycleBin);
    group.times.locationChange = KdbxTime(moved);
    final data = await importService().parse(Uint8List.fromList(await db.save()), libPassword);
    expect(data.deletionTimes[vaultlyIdFromUuid(victim.uuid)], moved.millisecondsSinceEpoch);
  });

  test('活动条目移动分组时采用位置变更时间', () async {
    final bytes = await exportService().exportKdbx(data: repo.allData(), libraryPassword: libPassword);
    final db = await openForTest(bytes, libPassword);
    final victim = db.root.allEntries.first;
    final group = db.createGroup(parent: db.root, name: '新分类');
    db.move(item: victim, target: group);
    final moved = DateTime.utc(2030, 1, 2);
    victim.times.locationChange = KdbxTime(moved);
    final data = await importService().parse(Uint8List.fromList(await db.save()), libPassword);
    final incoming = data.entries.firstWhere((e) => e.entry.id == vaultlyIdFromUuid(victim.uuid));
    expect(incoming.categoryName, '新分类');
    expect(incoming.entry.updatedAt, moved.millisecondsSinceEpoch);
  });

  test('外来自定义图标回退默认图标且不报错、不存储字节', () async {
    final bytes = await exportCurrent();
    final db = await openForTest(bytes, libPassword);
    // 注入一个不在 Vaultly 品牌表中的外来图标。
    final foreignUuid = KdbxUuid.fromBytes(
      Uint8List.fromList(List<int>.generate(16, (i) => i + 1)),
    );
    db.meta.customIcons[foreignUuid] = KdbxCustomIcon(
      data: Uint8List.fromList(List<int>.generate(64, (i) => i * 3)),
      name: 'foreign-icon',
    );
    final entry = db.root.allEntries.firstWhere(
      (e) => e.fields['Title']?.text == '内网平台',
    );
    entry.customIcon = foreignUuid;
    final patched = Uint8List.fromList(await db.save());

    final data = await importService().parse(patched, libPassword);
    final intra = data.entries.firstWhere((e) => e.entry.name == '内网平台');
    expect(intra.entry.icon, '', reason: '外来图标回退默认图标');
    // Vaultly 库内不存图标字节（条目无字节字段，仅 slug 引用）。
    expect(repo.store.state.entries, everyElement(
      predicate<AccountEntry>((e) => e.icon.isEmpty || e.icon == 'sinaweibo'),
    ));
  });
}

/// 测试辅助：直接以 kpasslib 打开导出字节（构造编辑场景用）。
Future<KdbxDatabase> openForTest(Uint8List bytes, String password) async {
  return KdbxDatabase.fromBytes(
    data: bytes,
    credentials: KdbxCredentials(
      password: ProtectedData.fromString(password),
    ),
  );
}

/// 确定性假渲染器：slug → 固定字节（只当不透明字节参与哈希）。
class _FakeRasterizer implements BrandIconRasterizer {
  @override
  Future<Uint8List?> render(Brand brand) async {
    return Uint8List.fromList('fake-png:${brand.slug}'.codeUnits);
  }
}
