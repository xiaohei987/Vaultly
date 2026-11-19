import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:vaultly/models/lan_sync_models.dart';
import 'package:vaultly/models/vault_models.dart';
import 'package:vaultly/models/vault_snapshot.dart';
import 'package:vaultly/services/crypto/cipher.dart';
import 'package:vaultly/services/vault_store.dart';

void main() {
  late Directory temp;
  late VaultStore store;
  late _ControlledCipher cipher;
  final key = Uint8List.fromList(List.generate(32, (i) => i + 1));

  setUp(() async {
    temp = Directory.systemTemp.createTempSync('vaultly_transaction');
    cipher = _ControlledCipher();
    store = VaultStore(file: File('${temp.path}/vault.vly'), cipher: cipher);
    await store.load(key);
  });
  tearDown(() => temp.deleteSync(recursive: true));

  test('事务校验失败和加密失败都不污染活动状态或文件', () async {
    final before = store.file.readAsBytesSync();
    await expectLater(
      store.mutate(key, (s) {
        s.tags.add(const Tag(id: 'temporary', name: '未提交'));
        throw StateError('校验失败');
      }),
      throwsStateError,
    );
    expect(store.state.tags, isEmpty);
    expect(store.file.readAsBytesSync(), before);
    cipher.fail = true;
    await expectLater(
      store.mutate(
        key,
        (s) => s.tags.add(const Tag(id: 'failed', name: '写盘失败')),
      ),
      throwsStateError,
    );
    expect(store.state.tags, isEmpty);
    expect(store.file.readAsBytesSync(), before);
    cipher.fail = false;
    await store.mutate(key, (s) => s.tags.add(const Tag(id: 'ok', name: '成功')));
    expect(store.state.tags.single.id, 'ok');
  });

  test('并发写入按顺序基于最新状态提交', () async {
    await Future.wait(
      List.generate(
        10,
        (i) => store.mutate(key, (s) {
          expect(s.tags.length, i);
          s.tags.add(Tag(id: '$i', name: '标签 $i'));
        }),
      ),
    );
    expect(store.state.tags.length, 10);
    final loaded = VaultStore(file: store.file);
    await loaded.load(key);
    expect(loaded.state.tags.length, 10);
  });

  test('加密等待期间锁定会使当前和排队写入失效', () async {
    final before = store.file.readAsBytesSync();
    cipher.block = true;
    final writing = store.mutate(
      key,
      (s) => s.tags.add(const Tag(id: 'late', name: '过期')),
    );
    final rejectedWriting = expectLater(writing, throwsStateError);
    final queued = store.mutate(key, (s) => s.tags.clear());
    final rejectedQueued = expectLater(queued, throwsStateError);
    await cipher.entered.future;
    store.lock();
    cipher.release.complete();
    await rejectedWriting;
    await rejectedQueued;
    expect(store.isLoaded, isFalse);
    expect(store.file.readAsBytesSync(), before);
  });

  test('旧库缺省无冲突队列，冲突上传加密保存但不进入备份快照', () async {
    expect(VaultState.fromJson({}).pendingLanSyncUploads, isEmpty);
    await store.mutate(
      key,
      (s) => s.pendingLanSyncUploads.add(
        const PendingLanSyncUpload(
          id: 'attempt',
          content: '密文上传载荷',
          createdAt: 1,
        ),
      ),
    );
    final loaded = VaultStore(file: store.file);
    await loaded.load(key);
    expect(loaded.state.pendingLanSyncUploads.single.content, '密文上传载荷');
    final s = loaded.state;
    final backup = BackupSnapshot.fromState(
      entries: s.entries,
      categoryList: s.categories,
      tagList: s.tags,
      history: s.passwordHistory,
    );
    expect(backup.encode(), isNot(contains('pendingLanSyncUploads')));
    expect(backup.encode(), isNot(contains('密文上传载荷')));
  });
}

class _ControlledCipher extends CipherService {
  bool fail = false;
  bool block = false;
  final entered = Completer<void>();
  final release = Completer<void>();

  @override
  Future<EncryptedBox> encrypt(List<int> plain, List<int> key) async {
    if (fail) throw StateError('模拟写入失败');
    if (block) {
      entered.complete();
      await release.future;
    }
    return super.encrypt(plain, key);
  }
}
