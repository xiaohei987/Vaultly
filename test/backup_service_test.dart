import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:vaultly/core/ids.dart';
import 'package:vaultly/models/entry_filter.dart';
import 'package:vaultly/models/vault_models.dart';
import 'package:vaultly/models/vault_snapshot.dart';
import 'package:vaultly/services/backup_service.dart';
import 'package:vaultly/services/crypto/kdf.dart';
import 'package:vaultly/services/vault_repository.dart';
import 'package:vaultly/services/vault_store.dart';

/// 加密备份导出与恢复验收（features/0002）：
/// - 无主密码不可解密 / 抽查无明文
/// - 完整恢复条目、分类、标签、密码历史、TOTP
/// - 错误主密码恢复失败、二次确认由 UI 负责
void main() {
  // 测试用小参数（生产 m=64MiB/t=3/p=1）。
  final kdf = const KdfService(memoryKiB: 1024, iterations: 1, parallelism: 1);
  final service = BackupService(kdf: kdf);

  VaultState buildSampleState() {
    final now = DateTime.now().millisecondsSinceEpoch;
    final categories = BuiltInCategories.names
        .map(
          (n) => Category(
            id: 'cat-$n',
            name: n,
            sortOrder: BuiltInCategories.names.indexOf(n),
            builtIn: true,
          ),
        )
        .toList();
    final tag = Tag(id: 'tag-1', name: '常用');
    final entry = AccountEntry(
      id: uuidV4(),
      categoryId: 'cat-邮箱',
      name: 'Gmail 主账号',
      account: 'me@example.com',
      password: 'P@ssw0rd-GENERATED',
      totpSecret: 'JBSWY3DPEHPK3PXP',
      note: '恢复码：xxxx-xxxx',
      favorite: true,
      tagIds: ['tag-1'],
      createdAt: now,
      updatedAt: now,
    );
    // 回收站中的条目也随备份导出。
    final trashed = AccountEntry(
      id: uuidV4(),
      categoryId: 'cat-其他',
      name: '已删除条目',
      password: 'trashed-pw',
      createdAt: now,
      updatedAt: now,
      deletedAt: now,
    );
    return VaultState(
      entries: [entry, trashed],
      categories: categories,
      tags: [tag],
      passwordHistory: [
        PasswordHistoryItem(
          id: uuidV4(),
          entryId: entry.id,
          password: 'old-password',
          changedAt: now,
        ),
      ],
    );
  }

  test('导出→恢复往返：条目/分类/标签/历史/TOTP 完整', () async {
    final state = buildSampleState();
    final snapshot = BackupSnapshot.fromState(
      entries: state.entries,
      categoryList: state.categories,
      tagList: state.tags,
      history: state.passwordHistory,
    );
    final bytes = await service.exportBackup(snapshot, 'master-pw-1');

    // 文件抽查无明文凭据。
    final asLatin = String.fromCharCodes(bytes);
    expect(asLatin.contains('P@ssw0rd-GENERATED'), isFalse);
    expect(asLatin.contains('me@example.com'), isFalse);
    expect(asLatin.contains('JBSWY3DPEHPK3PXP'), isFalse);
    expect(asLatin.contains('old-password'), isFalse);

    // 正确主密码恢复。
    final restored = await service.importBackup(bytes, 'master-pw-1');
    final restoredState = service.snapshotToState(restored);
    expect(restoredState.entries, hasLength(2), reason: '含回收站条目');
    final e = restoredState.entries.first;
    expect(e.name, 'Gmail 主账号');
    expect(e.account, 'me@example.com');
    expect(e.password, 'P@ssw0rd-GENERATED');
    expect(e.totpSecret, 'JBSWY3DPEHPK3PXP');
    expect(e.note, '恢复码：xxxx-xxxx');
    expect(e.favorite, isTrue);
    expect(restoredState.tags.single.name, '常用');
    expect(e.tagIds, hasLength(1));
    expect(restoredState.categories.map((c) => c.name),
        containsAll(BuiltInCategories.names));
    expect(restoredState.passwordHistory.single.password, 'old-password');
    // 回收站条目恢复后仍在回收站。
    final trashed = restoredState.entries.last;
    expect(trashed.name, '已删除条目');
    expect(trashed.deletedAt, isNotNull);
  });

  test('错误主密码恢复失败', () async {
    final state = buildSampleState();
    final snapshot = BackupSnapshot.fromState(
      entries: state.entries,
      categoryList: state.categories,
      tagList: state.tags,
      history: state.passwordHistory,
    );
    final bytes = await service.exportBackup(snapshot, 'right-pw');
    expect(
      () => service.importBackup(bytes, 'wrong-pw'),
      throwsA(isA<BackupException>()),
    );
  });

  test('损坏文件恢复失败', () async {
    final snapshot = BackupSnapshot.fromState(
      entries: buildSampleState().entries,
      categoryList: buildSampleState().categories,
      tagList: const [],
      history: const [],
    );
    final bytes = await service.exportBackup(snapshot, 'pw');
    final corrupted = List<int>.of(bytes);
    corrupted[corrupted.length - 20] ^= 0xFF;
    expect(
      () => service.importBackup(Uint8List.fromList(corrupted), 'pw'),
      throwsA(isA<BackupException>()),
    );
    // 非 .vaultly 文件。
    expect(
      () => service.importBackup(Uint8List.fromList('hello world'.codeUnits), 'pw'),
      throwsA(isA<BackupException>()),
    );
  });

  test('备份头含版本号与 Argon2id 参数（格式迁移预留）', () async {
    final snapshot = BackupSnapshot.fromState(
      entries: const [],
      categoryList: const [],
      tagList: const [],
      history: const [],
    );
    final bytes = await service.exportBackup(snapshot, 'pw');
    // magic "VLTB" + formatVersion=1 + m=1024 + t=1 + p=1。
    expect(bytes.sublist(0, 4), [0x56, 0x4C, 0x54, 0x42]);
    expect(bytes[4] | (bytes[5] << 8) | (bytes[6] << 16) | (bytes[7] << 24), 1);
    final m = bytes[8] | (bytes[9] << 8) | (bytes[10] << 16) | (bytes[11] << 24);
    expect(m, 1024);
  });

  test('快照 JSON 遵循 interfaces/0001 示例结构', () {
    final state = buildSampleState();
    final snapshot = BackupSnapshot.fromState(
      entries: state.entries,
      categoryList: state.categories,
      tagList: state.tags,
      history: state.passwordHistory,
    );
    final entry = snapshot.entries.first;
    expect(entry.category, '邮箱');
    expect(entry.tags, ['常用']);
    expect(entry.totp!.secret, 'JBSWY3DPEHPK3PXP');
    expect(entry.totp!.digits, 6);
    expect(entry.totp!.period, 30);
    expect(entry.history.single.password, 'old-password');
    // ISO 8601 时间。
    expect(entry.createdAt.isUtc, isTrue);
  });

  test('restoreAll 整库覆盖后仓库数据完整（覆盖当前库）', () async {
    // 走真实 VaultStore + VaultRepository 的 replaceAll 路径（UI 二次确认在页面层）。
    final tmp = Directory.systemTemp.createTempSync('vaultly_backup_repo');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final store = VaultStore(
      file: File('${tmp.path}${Platform.pathSeparator}v.vly'),
    );
    final dek = Uint8List.fromList(List<int>.generate(32, (i) => i + 3));
    await store.load(dek);
    final repo = VaultRepository(store: store, passwordHistoryLimit: 10);
    repo.dek = dek;

    // 现有库：一条旧条目 + 密码历史，应被恢复整体替换掉。
    final now = DateTime.now().millisecondsSinceEpoch;
    await repo.addEntries([
      AccountEntry(
        id: 'old-1',
        categoryId: 'cat-legacy',
        name: '旧条目',
        password: 'old-secret',
        createdAt: now,
        updatedAt: now,
      ),
    ]);

    final snapshot = BackupSnapshot.decode(
      '{"version":1,"exportedAt":"2026-11-01T00:00:00.000Z",'
      '"categories":["Apple","Google"],"tags":["常用"],'
      '"entries":[{"id":"e1","category":"Google","name":"Gmail",'
      '"account":"a@b.c","password":"pw","totp":null,"note":"","tags":["常用"],'
      '"favorite":false,"icon":"","color":"",'
      '"created_at":"2026-11-01T00:00:00Z","updated_at":"2026-11-01T00:00:00Z",'
      '"deleted_at":null,"history":[{"password":"old-pw",'
      '"changed_at":"2026-11-01T00:00:00Z"}]}]}',
    );
    final state = service.snapshotToState(snapshot);
    await repo.replaceAll(state);

    // 旧数据被清空，新数据完整（条目 / 分类 / 标签 / 历史）。
    expect(repo.entryById('old-1'), isNull);
    final entries = repo.filteredEntries(const EntryFilter());
    expect(entries.single.name, 'Gmail');
    expect(entries.single.categoryId,
        store.state.categories.firstWhere((c) => c.name == 'Google').id);
    // 旧版备份（快照仅 Apple / Google）恢复后自动补齐全部预置类型分类。
    expect(
      store.state.categories.map((c) => c.name),
      containsAll(BuiltInCategories.names),
    );
    expect(
      store.state.categories.firstWhere((c) => c.name == 'Apple').builtIn,
      isFalse,
    );
    expect(
      store.state.passwordHistory.single.password,
      'old-pw',
      reason: '恢复后密码历史随条目完整写入',
    );
    expect(repo.snapshot.tags.single.name, '常用');
    // 锁定后明文状态不可访问。
    repo.lock();
    expect(() => repo.snapshot, throwsStateError);
  });

  test('不支持的备份格式版本被拒绝', () async {
    final snapshot = BackupSnapshot.fromState(
      entries: const [],
      categoryList: const [],
      tagList: const [],
      history: const [],
    );
    final bytes = await service.exportBackup(snapshot, 'pw');
    final patched = List<int>.of(bytes)..[7] = 2; // formatVersion u32 LE → 2
    expect(
      () => service.importBackup(Uint8List.fromList(patched), 'pw'),
      throwsA(isA<BackupException>()),
    );
  });
}
