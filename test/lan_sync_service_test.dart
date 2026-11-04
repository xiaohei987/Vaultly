import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:vaultly/core/brands.dart';
import 'package:vaultly/models/vault_models.dart';
import 'package:vaultly/services/keepass/brand_icon_codec.dart';
import 'package:vaultly/services/keepass/kdbx_export_service.dart';
import 'package:vaultly/services/keepass/kdbx_import_service.dart';
import 'package:vaultly/services/keepass/lan_sync_service.dart';
import 'package:vaultly/services/vault_repository.dart';
import 'package:vaultly/services/vault_store.dart';

/// 局域网同步编排验收（features/0007 / ADR 0011「局域网同步通道设计」）：
/// - 开启即托管当前库导出内容（GET 可取，凭据随服务生成）；
/// - PUT 更新自动「合并导入 → 重导出」（Vaultly 中心副本语义）；
/// - 本机库变更自动重导出托管副本（changes/0023，KeePass 刷新即可取到最新）；
/// - 库密码不一致的 PUT 以 412 拒绝，托管内容保持；
/// - 扫码下载链接与扫码配置引导页链接（changes/0024）均免凭据、随停止失效；
/// - 锁库不停服（changes/0026）：锁定期间服务保持运行、写入被拒，解锁
///   重绑新仓库实例后同步恢复；停止后端口不可达，凭据与库密码丢弃；
/// - 日志红线：全程不出现库密码、令牌或条目明文。
void main() {
  const libPassword = 'sync-lib-pass-001';

  late Directory tmp;
  late VaultStore store;
  late VaultRepository repo;
  late LanSyncService service;
  late HttpClient client;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('vaultly_lan_test');
    store = VaultStore(file: File('${tmp.path}${Platform.pathSeparator}v.vly'));
    final dek = Uint8List.fromList(List<int>.generate(32, (i) => i + 5));
    await store.load(dek);
    store.state.categories.addAll(const [
      Category(id: 'cat-mail', name: '邮箱', sortOrder: 0, builtIn: true),
    ]);
    store.state.entries.addAll([
      const AccountEntry(
        id: '99998888-7777-4666-8555-444433332222',
        categoryId: 'cat-mail',
        name: '163 邮箱',
        account: 'user@163.com',
        password: 'pw-163-origin',
        note: '主邮箱',
        icon: 'mail163',
        createdAt: 1700000000000,
        updatedAt: 1700000100000,
      ),
    ]);
    repo = VaultRepository(store: store, passwordHistoryLimit: 3);
    repo.dek = dek;

    final fakeRasterizer = _FakeRasterizer();
    service = LanSyncService(
      exportService: KdbxExportService(
        brandCodec: BrandIconCodec(rasterizer: fakeRasterizer),
      ),
      importService: KdbxImportService(
        brandCodec: BrandIconCodec(rasterizer: fakeRasterizer),
      ),
    );
    client = HttpClient();
  });

  tearDown(() async {
    client.close(force: true);
    await service.stop();
    await repo.dispose();
    tmp.deleteSync(recursive: true);
  });

  String basicAuth(String user, String pass) =>
      'Basic ${base64Encode(utf8.encode('$user:$pass'))}';

  Future<List<int>> hostedGet() async {
    final req = await client.getUrl(Uri.parse(service.serviceAddress!));
    req.headers.set('Authorization', basicAuth(service.username, service.token));
    final res = await req.close();
    expect(res.statusCode, 200);
    final body = await res.fold<BytesBuilder>(
      BytesBuilder(),
      (b, c) => b..add(c),
    );
    return body.takeBytes();
  }

  Future<int> hostedPut(List<int> bytes, {String? ifMatch}) async {
    final req = await client.openUrl('PUT', Uri.parse(service.serviceAddress!));
    req.headers.set('Authorization', basicAuth(service.username, service.token));
    if (ifMatch != null) {
      req.headers.set('If-Match', ifMatch);
    }
    req.contentLength = bytes.length;
    req.add(bytes);
    final res = await req.close();
    await res.fold<BytesBuilder>(BytesBuilder(), (b, c) => b..add(c));
    return res.statusCode;
  }

  /// 等待防抖重导出生效：轮询至托管 ETag 离开 [before]（超时判失败）。
  Future<void> waitEtagChanged(String before) async {
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    while (service.etag == before) {
      if (DateTime.now().isAfter(deadline)) {
        fail('托管内容未在期限内重导出');
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  test('开启即托管：GET 返回可解析的库导出内容，凭据齐备', () async {
    expect(service.isRunning, isFalse);
    await service.start(repository: repo, libraryPassword: libPassword);
    expect(service.isRunning, isTrue);
    expect(service.username, isNotEmpty);
    expect(service.token, isNotEmpty);
    expect(service.token.length, 32);
    expect(service.serviceAddress, startsWith('http://'));
    expect(service.serviceAddress, endsWith(LanSyncService.hostedFileName));

    final bytes = await hostedGet();
    final data = await KdbxImportService(
      brandCodec: BrandIconCodec(rasterizer: _FakeRasterizer()),
    ).parse(Uint8List.fromList(bytes), libPassword);
    expect(data.entryCount, 1);
    expect(data.entries.first.entry.name, '163 邮箱');
  });

  test('库未解锁开启失败', () async {
    repo.lock();
    await expectLater(
      service.start(repository: repo, libraryPassword: libPassword),
      throwsA(isA<StateError>()),
    );
  });

  test('锁库不停服：锁定期间服务仍运行且写入被拒，重绑新仓库后同步恢复（changes/0026）',
      () async {
    await service.start(repository: repo, libraryPassword: libPassword);
    final port = service.port!;
    final etagAtStart = service.etag!;

    // 模拟锁库（session.lock()）：仓库 DEK 清空，服务保持运行。
    repo.lock();
    expect(service.isRunning, isTrue, reason: '锁库不停服（changes/0026）');
    expect(service.port, port);

    // 锁定期间 KeePass 侧写入被拒（412），托管内容不变。
    final edited = await _editedKdbx(
      exportService: KdbxExportService(
        brandCodec: BrandIconCodec(rasterizer: _FakeRasterizer()),
      ),
      libraryPassword: libPassword,
      newPassword: 'pw-while-locked',
      newerUpdatedAt: 1800000000000,
    );
    final status = await hostedPut(edited, ifMatch: service.etag);
    expect(status, 412);
    expect(service.etag, etagAtStart);

    // 模拟解锁（session._openWithDek）：解锁会话以新仓库实例重建。
    final newRepo = await _freshRepo(
      dir: tmp,
      fileName: 'v2.vly',
      password: 'pw-163-origin',
    );
    addTearDown(newRepo.dispose);
    await service.rebind(newRepo);
    expect(service.isRunning, isTrue);
    expect(service.port, port, reason: '重绑复用同一服务会话，凭据不变');

    // 新仓库上的本机变更重新进入托管副本：变更监听已随重绑恢复。
    final entry = newRepo.store.state.entries.first;
    await newRepo.upsertEntry(entry.copyWith(password: 'pw-after-rebind'));
    await waitEtagChanged(etagAtStart);
    final hosted = await hostedGet();
    final data = await KdbxImportService(
      brandCodec: BrandIconCodec(rasterizer: _FakeRasterizer()),
    ).parse(Uint8List.fromList(hosted), libPassword);
    expect(data.entries.first.entry.password, 'pw-after-rebind');
  });

  test('重绑换库：新仓库数据与托管副本不一致时自动重导出校准（changes/0026）',
      () async {
    await service.start(repository: repo, libraryPassword: libPassword);
    final etagBefore = service.etag!;

    // 换库场景（如恢复备份）：新仓库条目密码与已托管快照不同。
    final newRepo = await _freshRepo(
      dir: tmp,
      fileName: 'v3.vly',
      password: 'pw-restored',
    );
    addTearDown(newRepo.dispose);
    await service.rebind(newRepo);

    await waitEtagChanged(etagBefore);
    final hosted = await hostedGet();
    final data = await KdbxImportService(
      brandCodec: BrandIconCodec(rasterizer: _FakeRasterizer()),
    ).parse(Uint8List.fromList(hosted), libPassword);
    expect(data.entries.first.entry.password, 'pw-restored');
  });

  test('服务未运行时 rebind 为 no-op', () async {
    await service.rebind(repo);
    expect(service.isRunning, isFalse);
    expect(service.serviceAddress, isNull);
  });

  test('扫码下载链接形如 /download?token=…，下载令牌独立于 WebDAV 令牌', () async {
    await service.start(repository: repo, libraryPassword: libPassword);
    expect(service.downloadUrl, isNotNull);
    expect(
      service.downloadUrl,
      contains(':${service.port}/download?token='),
    );
    expect(service.downloadToken.length, 32);
    expect(
      service.downloadToken,
      isNot(service.token),
      reason: '下载令牌独立于 Basic Auth 令牌（changes/0018）',
    );
    // 下载链接中的令牌与服务暴露的下载令牌一致。
    expect(
      Uri.parse(service.downloadUrl!).queryParameters['token'],
      service.downloadToken,
    );
    expect(
      service.downloadUrl,
      isNot(contains('@')),
      reason: '不得回退为 userinfo 带凭据形式（changes/0018 变更原因）',
    );
  });

  test('扫码下载端到端：免凭据 GET 下载链接得到可解析 KDBX', () async {
    await service.start(repository: repo, libraryPassword: libPassword);
    final req = await client.getUrl(Uri.parse(service.downloadUrl!));
    final res = await req.close();
    expect(res.statusCode, 200);
    expect(res.headers.value('content-disposition'), contains('attachment'));
    final bytes = await res.fold<BytesBuilder>(
      BytesBuilder(),
      (b, c) => b..add(c),
    );
    final data = await KdbxImportService(
      brandCodec: BrandIconCodec(rasterizer: _FakeRasterizer()),
    ).parse(Uint8List.fromList(bytes.takeBytes()), libPassword);
    expect(data.entryCount, 1);
    expect(data.entries.first.entry.name, '163 邮箱');
  });

  test('扫码下载：令牌不符的下载请求被拒绝', () async {
    await service.start(repository: repo, libraryPassword: libPassword);
    final bad = Uri.parse(service.downloadUrl!).replace(
      queryParameters: {'token': '0' * 32},
    );
    final req = await client.getUrl(bad);
    final res = await req.close();
    expect(res.statusCode, 403);
  });

  test('扫码配置引导页链接形如 /setup?token=…，与下载端点同一令牌（changes/0024）', () async {
    await service.start(repository: repo, libraryPassword: libPassword);
    expect(service.setupUrl, isNotNull);
    expect(service.setupUrl, contains(':${service.port}/setup?token='));
    expect(
      Uri.parse(service.setupUrl!).queryParameters['token'],
      service.downloadToken,
      reason: '引导页与下载端点同一令牌体系（changes/0024）',
    );
    expect(service.setupUrl, isNot(contains('@')));
  });

  test('扫码配置引导页端到端：免凭据 GET 得到含凭据与下载链接的自包含页面', () async {
    await service.start(repository: repo, libraryPassword: libPassword);
    final req = await client.getUrl(Uri.parse(service.setupUrl!));
    final res = await req.close();
    expect(res.statusCode, 200);
    expect(res.headers.value('content-type'), contains('text/html'));
    final body = await utf8.decoder.bind(res).join();
    // 路径一：下载按钮指向既有下载端点。
    expect(body, contains('/download?token=${service.downloadToken}'));
    // 路径二：WebDAV 写凭据直接展示。
    expect(body, contains(service.username));
    expect(body, contains(service.token));
    // 自包含：无任何外部资源引用。
    expect(body, isNot(contains('<link')));
    expect(body, isNot(contains('src="http')));
    expect(body, isNot(contains('href="http')));
  });

  test('扫码配置引导页：令牌不符的请求被拒绝', () async {
    await service.start(repository: repo, libraryPassword: libPassword);
    final bad = Uri.parse(service.setupUrl!).replace(
      queryParameters: {'token': '0' * 32},
    );
    final req = await client.getUrl(bad);
    final res = await req.close();
    expect(res.statusCode, 403);
  });

  test('PUT 更新 → 自动合并入库 → 重导出覆盖托管文件', () async {
    await service.start(repository: repo, libraryPassword: libPassword);
    final etagBefore = service.etag!;

    // 模拟 iOS 端编辑：以「外部副本」视角构造修改后的 KDBX（改密码并抬高
    // 修改时间），经 PUT 上传。
    final edited = await _editedKdbx(
      exportService: KdbxExportService(
        brandCodec: BrandIconCodec(rasterizer: _FakeRasterizer()),
      ),
      libraryPassword: libPassword,
      newPassword: 'pw-163-edited-by-ios',
      newerUpdatedAt: 1800000000000,
    );
    final status = await hostedPut(edited, ifMatch: etagBefore);
    expect(status, 204);

    // 合并生效：Vaultly 库内条目已更新为新密码（密码历史记旧值）。
    final entry = repo.store.state.entries.first;
    expect(entry.password, 'pw-163-edited-by-ios');
    expect(
      repo.store.state.passwordHistory
          .where((h) => h.entryId == entry.id)
          .map((h) => h.password),
      contains('pw-163-origin'),
    );

    // 重导出生效：托管内容已刷新为新导出（可再解析出新密码）。
    final hosted = await hostedGet();
    final data = await KdbxImportService(
      brandCodec: BrandIconCodec(rasterizer: _FakeRasterizer()),
    ).parse(Uint8List.fromList(hosted), libPassword);
    expect(data.entries.first.entry.password, 'pw-163-edited-by-ios');
    expect(service.etag, isNot(etagBefore));
  });

  test('本机库变更自动重导出：改密码后托管副本随之刷新（changes/0023）', () async {
    await service.start(repository: repo, libraryPassword: libPassword);
    final etagBefore = service.etag!;

    // 本机（Vaultly 侧）走正常写路径改条目：触发变更广播 → 防抖重导出。
    final entry = repo.store.state.entries.first;
    await repo.upsertEntry(
      entry.copyWith(password: 'pw-163-local-edit'),
    );
    expect(service.etag, etagBefore, reason: '防抖到期前托管内容不变');

    await waitEtagChanged(etagBefore);

    // 托管副本已是新导出：可再解析出本机新密码。
    final hosted = await hostedGet();
    final data = await KdbxImportService(
      brandCodec: BrandIconCodec(rasterizer: _FakeRasterizer()),
    ).parse(Uint8List.fromList(hosted), libPassword);
    expect(data.entries.first.entry.password, 'pw-163-local-edit');
  });

  test('本机库变更重导出对合并广播幂等：PUT 合并后不再无谓覆盖', () async {
    await service.start(repository: repo, libraryPassword: libPassword);
    final edited = await _editedKdbx(
      exportService: KdbxExportService(
        brandCodec: BrandIconCodec(rasterizer: _FakeRasterizer()),
      ),
      libraryPassword: libPassword,
      newPassword: 'pw-merged-once',
      newerUpdatedAt: 1800000000000,
    );
    await hostedPut(edited, ifMatch: service.etag);
    final etagAfterMerge = service.etag!;

    // 合并路径自身的广播触发的重导出与已托管内容一致：ETag 保持不变。
    await Future<void>.delayed(
      LanSyncService.defaultReexportDebounce + const Duration(milliseconds: 300),
    );
    expect(service.etag, etagAfterMerge);
  });

  test('库密码不一致的 PUT 以 412 拒绝，托管内容保持', () async {
    await service.start(repository: repo, libraryPassword: libPassword);
    final etagBefore = service.etag!;

    // 用另一个库密码导出的内容（模拟密码漂移的客户端写）。
    final foreign = await _editedKdbx(
      exportService: KdbxExportService(
        brandCodec: BrandIconCodec(rasterizer: _FakeRasterizer()),
      ),
      libraryPassword: 'a-totally-different-pass',
      newPassword: 'pw-foreign',
      newerUpdatedAt: 1800000000000,
    );
    final status = await hostedPut(foreign, ifMatch: etagBefore);
    expect(status, 412);
    expect(service.etag, etagBefore, reason: '拒绝后托管内容不变');

    // 库数据同样未被触碰。
    expect(repo.store.state.entries.first.password, 'pw-163-origin');
  });

  test('无 If-Match 的 PUT 正常接受（客户端不支持 ETag 时兜底）', () async {
    await service.start(repository: repo, libraryPassword: libPassword);
    final edited = await _editedKdbx(
      exportService: KdbxExportService(
        brandCodec: BrandIconCodec(rasterizer: _FakeRasterizer()),
      ),
      libraryPassword: libPassword,
      newPassword: 'pw-no-ifmatch',
      newerUpdatedAt: 1800000000000,
    );
    final status = await hostedPut(edited);
    expect(status, 204);
    expect(repo.store.state.entries.first.password, 'pw-no-ifmatch');
  });

  test('会话凭据透传：指定令牌与下载令牌时复用，不重新生成（changes/0028）',
      () async {
    await service.start(
      repository: repo,
      libraryPassword: libPassword,
      sessionToken: 'a' * 32,
      downloadToken: 'b' * 32,
    );
    expect(service.token, 'a' * 32);
    expect(service.downloadToken, 'b' * 32);
    expect(
      service.downloadUrl,
      contains('token=${'b' * 32}'),
      reason: '扫码链接按预置令牌构造',
    );
  });

  test('首选端口被占用时顺延重试绑定（changes/0028）', () async {
    final occupier = await ServerSocket.bind(InternetAddress.anyIPv4, 0);
    final busyPort = occupier.port;
    try {
      await service.start(
        repository: repo,
        libraryPassword: libPassword,
        preferredPort: busyPort,
      );
      expect(service.isRunning, isTrue);
      expect(service.port, greaterThan(busyPort));
      expect(
        service.port,
        lessThanOrEqualTo(busyPort + LanSyncService.portCandidates),
        reason: '在首选端口起的候选范围内顺延',
      );
    } finally {
      await occupier.close();
    }
  });

  test('停止后端口不再可达，凭据与地址全部失效', () async {
    await service.start(repository: repo, libraryPassword: libPassword);
    final port = service.port!;
    expect(service.isRunning, isTrue);
    await service.stop();
    expect(service.isRunning, isFalse);
    expect(service.port, isNull);
    expect(service.serviceAddress, isNull);
    expect(service.downloadUrl, isNull, reason: '扫码下载链接随停止失效');
    expect(service.setupUrl, isNull, reason: '扫码配置引导页链接随停止失效');
    expect(service.token, '');
    expect(service.username, '');
    expect(service.downloadToken, '');

    final probe = HttpClient();
    try {
      final req = await probe.getUrl(Uri.parse('http://127.0.0.1:$port/'));
      final res = await req.close();
      await res.fold<BytesBuilder>(BytesBuilder(), (b, c) => b..add(c));
      fail('停止后端口仍可达');
    } on Object catch (_) {
      // 预期：连接失败（端口已关闭）。
    } finally {
      probe.close(force: true);
    }
  });

  test('日志红线：方法路径状态码之外不出现令牌 / 库密码 / 条目明文', () async {
    await service.start(repository: repo, libraryPassword: libPassword);
    await hostedGet();
    // 扫码下载 / 引导页请求同样纳入红线检查（查询参数令牌不得落入日志）。
    final dl = await client.getUrl(Uri.parse(service.downloadUrl!));
    await dl.close();
    final setup = await client.getUrl(Uri.parse(service.setupUrl!));
    await setup.close();
    final edited = await _editedKdbx(
      exportService: KdbxExportService(
        brandCodec: BrandIconCodec(rasterizer: _FakeRasterizer()),
      ),
      libraryPassword: libPassword,
      newPassword: 'pw-log-redline-check',
      newerUpdatedAt: 1800000000000,
    );
    await hostedPut(edited, ifMatch: service.etag);

    final logs = service.server.logLines.join('\n');
    expect(logs, isNot(contains(service.token)));
    expect(logs, isNot(contains(service.downloadToken)));
    expect(logs, isNot(contains(libPassword)));
    expect(logs, isNot(contains('pw-163-origin')));
    expect(logs, isNot(contains('pw-log-redline-check')));
    expect(logs, isNot(contains('user@163.com')));
  });
}

/// 构造一份「外部编辑后」的 KDBX：基于当前库导出，改密码并抬高修改时间。
Future<Uint8List> _editedKdbx({
  required KdbxExportService exportService,
  required String libraryPassword,
  required String newPassword,
  required int newerUpdatedAt,
}) async {
  // 独立临时库模拟外部端（iOS）副本。
  final tmp = Directory.systemTemp.createTempSync('vaultly_lan_peer');
  try {
    final peerStore =
        VaultStore(file: File('${tmp.path}${Platform.pathSeparator}p.vly'));
    final dek = Uint8List.fromList(List<int>.generate(32, (i) => i + 11));
    await peerStore.load(dek);
    peerStore.state.categories.addAll(const [
      Category(id: 'cat-mail', name: '邮箱', sortOrder: 0, builtIn: true),
    ]);
    peerStore.state.entries.addAll([
      const AccountEntry(
        id: '99998888-7777-4666-8555-444433332222',
        categoryId: 'cat-mail',
        name: '163 邮箱',
        account: 'user@163.com',
        password: 'placeholder',
        note: '主邮箱',
        icon: 'mail163',
        createdAt: 1700000000000,
        updatedAt: 0,
      ),
    ]);
    peerStore.state.entries[0] = peerStore.state.entries.first.copyWith(
      password: newPassword,
      updatedAt: newerUpdatedAt,
    );
    final bytes = await exportService.exportKdbx(
      data: peerStore.allDataOf(),
      libraryPassword: libraryPassword,
    );
    return bytes;
  } finally {
    tmp.deleteSync(recursive: true);
  }
}

/// 构造一个与主测试库同数据的全新仓库实例（模拟解锁会话重建仓库）。
Future<VaultRepository> _freshRepo({
  required Directory dir,
  required String fileName,
  required String password,
}) async {
  final store = VaultStore(file: File('${dir.path}${Platform.pathSeparator}$fileName'));
  final dek = Uint8List.fromList(List<int>.generate(32, (i) => i + 5));
  await store.load(dek);
  store.state.categories.addAll(const [
    Category(id: 'cat-mail', name: '邮箱', sortOrder: 0, builtIn: true),
  ]);
  store.state.entries.addAll([
    AccountEntry(
      id: '99998888-7777-4666-8555-444433332222',
      categoryId: 'cat-mail',
      name: '163 邮箱',
      account: 'user@163.com',
      password: password,
      note: '主邮箱',
      icon: 'mail163',
      createdAt: 1700000000000,
      updatedAt: 1700000100000,
    ),
  ]);
  final repo = VaultRepository(store: store, passwordHistoryLimit: 3);
  repo.dek = dek;
  return repo;
}

/// 测试内便于从 store 直接取全量数据的辅助。
extension on VaultStore {  FullVaultData allDataOf() {
    final entries = [...state.entries];
    return FullVaultData(
      entries: entries,
      categories: state.categories,
      tags: state.tags,
      history: const [],
    );
  }
}

/// 确定性假渲染器。
class _FakeRasterizer implements BrandIconRasterizer {
  @override
  Future<Uint8List?> render(Brand brand) async {
    return Uint8List.fromList('fake:${brand.slug}'.codeUnits);
  }
}
