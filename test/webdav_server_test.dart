import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:vaultly/services/keepass/webdav_server.dart';

/// 最小 WebDAV 服务器验收（features/0007 / ADR 0011）：
/// - 未持令牌的设备无法经 WebDAV 读取文件（401）；
/// - ETag / If-Match 乐观并发：过期并发写以 412 拒绝；
/// - PROPFIND / GET / PUT 基本行为正确；
/// - 扫码下载端点（changes/0018）：免 Basic Auth、凭下载令牌放行、
///   attachment 响应直传托管字节，无令牌 / 令牌不符一律拒绝；
/// - 停止后端口不再可达，凭据（含下载令牌）丢弃；
/// - 指定端口与预置下载令牌启动（changes/0028）：按端口绑定、令牌复用；
/// - 日志红线：日志不出现令牌、凭据或文件内容。
void main() {
  const username = 'user-x9';
  const token = 'test-token-0123456789abcdef';
  const host = '127.0.0.1';
  final initial = Uint8List.fromList(List<int>.generate(256, (i) => i & 0xff));

  late WebDavServer server;
  late HttpClient client;

  String basicAuth(String user, String pass) =>
      'Basic ${base64Encode(utf8.encode('$user:$pass'))}';

  setUp(() async {
    server = WebDavServer();
    await server.start(
      username: username,
      token: token,
      initialContent: initial,
    );
    client = HttpClient();
  });

  tearDown(() async {
    client.close(force: true);
    await server.stop();
  });

  test('指定端口与预置下载令牌启动：按端口绑定、下载令牌复用（changes/0028）', () async {
    // 探测一个空闲端口后释放，再要求服务绑定该端口。
    final probe = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final freePort = probe.port;
    await probe.close();

    final fixed = WebDavServer();
    addTearDown(fixed.stop);
    await fixed.start(
      username: username,
      token: token,
      initialContent: initial,
      port: freePort,
      downloadToken: 'preset-download-token',
    );
    expect(fixed.port, freePort);
    expect(fixed.downloadToken, 'preset-download-token');

    // 该端口可达，且下载端点按预置令牌放行。
    final req = await client.getUrl(
      Uri.parse('http://$host:$freePort/download?token=preset-download-token'),
    );
    final res = await req.close();
    expect(res.statusCode, 200);
  });

  Future<HttpClientResponse> request(
    String method,
    String path, {
    Map<String, String> headers = const {},
    List<int>? body,
  }) async {
    final req = await client.openUrl(
      method,
      Uri.parse('http://$host:${server.port!}$path'),
    );
    headers.forEach(req.headers.set);
    final content = body ?? utf8.encode('');
    req.contentLength = content.length;
    if (content.isNotEmpty) {
      req.add(content);
    }
    final res = await req.close();
    return res;
  }

  /// 读取当前托管内容（认证 GET）。
  Future<List<int>> readHosted() async {
    final res = await request(
      'GET',
      '/vaultly.kdbx',
      headers: {'Authorization': basicAuth(username, token)},
    );
    final body = await res.fold<BytesBuilder>(
      BytesBuilder(),
      (b, c) => b..add(c),
    );
    return body.takeBytes();
  }

  test('未认证请求一律 401（GET / PUT / PROPFIND）', () async {
    for (final method in ['GET', 'PUT', 'PROPFIND']) {
      final res = await request(method, '/vaultly.kdbx');
      expect(res.statusCode, 401, reason: method);
      expect(res.headers.value('www-authenticate'), contains('Basic'));
    }
  });

  test('令牌错误 401；用户名错误 401', () async {
    final wrongToken = await request(
      'GET',
      '/vaultly.kdbx',
      headers: {'Authorization': basicAuth(username, 'bad-token')},
    );
    expect(wrongToken.statusCode, 401);
    final wrongUser = await request(
      'GET',
      '/vaultly.kdbx',
      headers: {'Authorization': basicAuth('nobody', token)},
    );
    expect(wrongUser.statusCode, 401);
  });

  test('持令牌 GET 返回托管内容与 ETag', () async {
    final res = await request(
      'GET',
      '/vaultly.kdbx',
      headers: {'Authorization': basicAuth(username, token)},
    );
    expect(res.statusCode, 200);
    final etag = res.headers.value('etag')!;
    final body = await res.fold<BytesBuilder>(
      BytesBuilder(),
      (b, c) => b..add(c),
    );
    expect(body.takeBytes(), initial);
    expect(etag, server.etag);
  });

  test('updateContent 替换托管内容：GET 返回新字节，ETag 随之更新（changes/0023）', () async {
    final etagBefore = server.etag!;
    final replacement = Uint8List.fromList(
      List<int>.generate(128, (i) => (i * 3) & 0xff),
    );
    expect(replacement, isNot(initial));

    server.updateContent(replacement);

    expect(server.etag, isNot(etagBefore));
    final body = await readHosted();
    expect(body, replacement);
  });

  test('PROPFIND 返回 207 且包含文件名与 ETag', () async {
    final res = await request(
      'PROPFIND',
      '/vaultly.kdbx',
      headers: {'Authorization': basicAuth(username, token), 'Depth': '1'},
    );
    expect(res.statusCode, 207);
    final body = await utf8.decoder.bind(res).join();
    expect(body, contains('vaultly.kdbx'));
    expect(body, contains(server.etag!));
    expect(body, contains('multistatus'));
  });

  test('PROPFIND 集合与文件的 Depth 0 属性符合路径语义', () async {
    final headers = {'Authorization': basicAuth(username, token), 'Depth': '0'};
    final root = await request('PROPFIND', '/', headers: headers);
    final rootXml = await utf8.decoder.bind(root).join();
    expect(rootXml, contains('<D:collection/>'));
    expect(rootXml, isNot(contains('vaultly.kdbx')));
    final file = await request('PROPFIND', '/vaultly.kdbx', headers: headers);
    final fileXml = await utf8.decoder.bind(file).join();
    expect(fileXml, contains('vaultly.kdbx'));
    expect(fileXml, isNot(contains('<D:collection/>')));
  });

  test('PUT 更新托管内容并返回新 ETag；GET 可见', () async {
    final etagBefore = server.etag!;
    final newContent = utf8.encode('updated-kdbx-content');
    final res = await request(
      'PUT',
      '/vaultly.kdbx',
      headers: {
        'Authorization': basicAuth(username, token),
        'If-Match': etagBefore,
        'Content-Type': 'application/octet-stream',
      },
      body: newContent,
    );
    expect(res.statusCode, 204);
    expect(server.etag, isNotNull);
    expect(server.etag, isNot(etagBefore));

    final res2 = await request(
      'GET',
      '/vaultly.kdbx',
      headers: {'Authorization': basicAuth(username, token)},
    );
    final body = await utf8.decoder.bind(res2).join();
    expect(body, 'updated-kdbx-content');
  });

  test('并发相同 If-Match 只允许一个写入成功', () async {
    final entered = Completer<void>();
    final release = Completer<void>();
    var calls = 0;
    server.onPut = (bytes) async {
      calls++;
      entered.complete();
      await release.future;
      return const WebDavPutOutcome.acceptAsIs();
    };
    final headers = {
      'Authorization': basicAuth(username, token),
      'If-Match': server.etag!,
    };
    final first = request(
      'PUT',
      '/vaultly.kdbx',
      headers: headers,
      body: [1, 2, 3],
    );
    await entered.future;
    final second = request(
      'PUT',
      '/vaultly.kdbx',
      headers: headers,
      body: [4, 5, 6],
    );
    await Future<void>.delayed(const Duration(milliseconds: 30));
    release.complete();
    expect((await first).statusCode, 204);
    expect((await second).statusCode, 412);
    expect(calls, 1);
    expect(await readHosted(), [1, 2, 3]);
  });

  test('多次 HEAD 不改变修改时间，且长度与实际文件一致', () async {
    final auth = {'Authorization': basicAuth(username, token)};
    final first = await request('HEAD', '/vaultly.kdbx', headers: auth);
    final modified = first.headers.value('last-modified');
    final length = first.contentLength;
    await first.drain<void>();
    await Future<void>.delayed(const Duration(milliseconds: 1100));
    final second = await request('HEAD', '/vaultly.kdbx', headers: auth);
    expect(second.headers.value('last-modified'), modified);
    expect(second.contentLength, length);
    await second.drain<void>();
    expect((await readHosted()).length, length);
  });

  test('未知文件路径不能读取或覆盖托管库', () async {
    for (final method in ['GET', 'HEAD', 'PUT', 'PROPFIND']) {
      final response = await request(
        method,
        '/other.kdbx',
        headers: {'Authorization': basicAuth(username, token)},
      );
      expect(response.statusCode, 404);
      await response.drain<void>();
    }
  });

  test('过期 If-Match 以 412 拒绝（ETag 乐观并发）', () async {
    final staleEtag = '"stale-etag-value"';
    final res = await request(
      'PUT',
      '/vaultly.kdbx',
      headers: {
        'Authorization': basicAuth(username, token),
        'If-Match': staleEtag,
      },
      body: utf8.encode('stale-write'),
    );
    expect(res.statusCode, 412);
    // 拒绝后内容不变（字节级比较，初始内容为二进制 pattern）。
    expect(await readHosted(), initial);
  });

  test('onPut 拒绝（合并失败语义）→ 412 且内容保持', () async {
    server.onPut = (_) async => const WebDavPutOutcome.rejected();
    final res = await request(
      'PUT',
      '/vaultly.kdbx',
      headers: {'Authorization': basicAuth(username, token)},
      body: utf8.encode('should-be-rejected'),
    );
    expect(res.statusCode, 412);
    expect(await readHosted(), initial);
  });

  test('onPut 替换内容（合并 + 重导出语义）→ 返回重导出字节', () async {
    final reexported = utf8.encode('merged-and-reexported');
    server.onPut = (_) async =>
        WebDavPutOutcome.accepted(Uint8List.fromList(reexported));
    final res = await request(
      'PUT',
      '/vaultly.kdbx',
      headers: {'Authorization': basicAuth(username, token)},
      body: utf8.encode('client-edit'),
    );
    expect(res.statusCode, 204);
    expect(utf8.decode(await readHosted()), 'merged-and-reexported');
  });

  test('未支持方法 405', () async {
    final res = await request(
      'DELETE',
      '/vaultly.kdbx',
      headers: {'Authorization': basicAuth(username, token)},
    );
    expect(res.statusCode, 405);
  });

  test('OPTIONS 声明支持的方法', () async {
    final res = await request(
      'OPTIONS',
      '/',
      headers: {'Authorization': basicAuth(username, token)},
    );
    expect(res.statusCode, 200);
    expect(res.headers.value('dav'), isNotNull);
    expect(res.headers.value('allow'), contains('PROPFIND'));
  });

  test('停止后端口不再可达（锁库停服验收）', () async {
    final portBefore = server.port!;
    await server.stop();
    expect(server.isRunning, isFalse);
    expect(server.token, '', reason: '令牌随服务停止丢弃');
    expect(server.username, '', reason: '用户名随服务停止丢弃');
    // 端口不应再有监听者。
    await expectLater(
      () => request(
        'GET',
        '/vaultly.kdbx',
        headers: {'Authorization': basicAuth(username, token)},
      ),
      throwsA(anything),
    );
    // 复用旧端口直接连接也应失败。
    final probe = HttpClient();
    try {
      final req = await probe.openUrl(
        'GET',
        Uri.parse('http://$host:$portBefore/'),
      );
      final res = await req.close();
      // 若竟连上（理论不该），读掉响应避免悬挂。
      await res.fold<BytesBuilder>(BytesBuilder(), (b, c) => b..add(c));
      fail('停止后端口仍可达');
    } on Object catch (_) {
      // 预期：连接失败。
    } finally {
      probe.close(force: true);
    }
  });

  test('日志红线：日志只含方法 / 路径 / 状态码，无令牌与内容', () async {
    await request(
      'GET',
      '/vaultly.kdbx',
      headers: {'Authorization': basicAuth(username, token)},
    );
    await request(
      'PUT',
      '/vaultly.kdbx',
      headers: {'Authorization': basicAuth(username, token)},
      body: utf8.encode('secret-content-that-must-not-appear'),
    );
    final all = server.logLines.join('\n');
    expect(all, isNot(contains(token)));
    expect(all, isNot(contains(username)));
    expect(all, isNot(contains('secret-content')));
    for (final line in server.logLines) {
      expect(line, matches(RegExp(r'^\w+ [\w./-]* -> \d{3}$')));
    }
  });

  // ---- 扫码下载端点（changes/0018）----

  test('下载令牌与 WebDAV 令牌相互独立，均为 32 位十六进制', () {
    expect(server.downloadToken, isNotEmpty);
    expect(server.downloadToken.length, 32);
    expect(server.downloadToken, matches(RegExp(r'^[0-9a-f]{32}$')));
    expect(
      server.downloadToken,
      isNot(token),
      reason: '下载令牌独立于 Basic Auth 令牌：链接泄露不获得写入能力',
    );
  });

  test('扫码下载：免凭据 GET /download?token=… 返回 attachment 托管内容', () async {
    final res = await request('GET', '/download?token=${server.downloadToken}');
    expect(res.statusCode, 200);
    expect(res.headers.value('content-disposition'), contains('attachment'));
    expect(
      res.headers.value('content-disposition'),
      contains('filename="vaultly.kdbx"'),
    );
    expect(res.headers.value('etag'), server.etag);
    final body = await res.fold<BytesBuilder>(
      BytesBuilder(),
      (b, c) => b..add(c),
    );
    expect(body.takeBytes(), initial);
  });

  test('扫码下载：无令牌 / 令牌不符一律拒绝且不泄露内容', () async {
    final noToken = await request('GET', '/download');
    expect(noToken.statusCode, 403);
    final wrongToken = await request('GET', '/download?token=${'0' * 32}');
    expect(wrongToken.statusCode, 403);
    // 拒绝路径同样不得返回托管内容。
    final body = await utf8.decoder.bind(noToken).join();
    expect(body, isNot(contains('vaultly')));
    // Basic Auth 令牌不能替代下载令牌（两通道凭据互不相通）。
    final withBasic = await request(
      'GET',
      '/download',
      headers: {'Authorization': basicAuth(username, token)},
    );
    expect(withBasic.statusCode, 403);
  });

  test('扫码下载：仅支持 GET（其余方法 405）', () async {
    for (final method in ['PUT', 'PROPFIND', 'OPTIONS']) {
      final res = await request(
        method,
        '/download?token=${server.downloadToken}',
        body: method == 'PUT' ? utf8.encode('x') : null,
      );
      expect(res.statusCode, 405, reason: method);
    }
  });

  test('扫码下载日志红线：查询参数令牌不落入日志', () async {
    await request('GET', '/download?token=${server.downloadToken}');
    final all = server.logLines.join('\n');
    expect(all, isNot(contains(server.downloadToken)));
    expect(server.logLines, contains('GET download -> 200'));
    for (final line in server.logLines) {
      expect(line, isNot(contains('?')), reason: '日志只记路径不记查询参数');
    }
  });

  test('停止后下载令牌随会话丢弃', () async {
    expect(server.downloadToken, isNotEmpty);
    await server.stop();
    expect(server.downloadToken, '', reason: '下载令牌随服务停止丢弃');
  });

  // ---- 扫码配置引导页（changes/0024）----

  test('引导页：免凭据 GET /setup?token=… 返回自包含 HTML（下载链接 + 凭据 + 指引）', () async {
    final res = await request('GET', '/setup?token=${server.downloadToken}');
    expect(res.statusCode, 200);
    expect(res.headers.value('content-type'), contains('text/html'));
    final body = await utf8.decoder.bind(res).join();
    expect(body, startsWith('<!DOCTYPE html>'));
    // 路径一：「下载库文件」按钮指向既有下载端点（同一令牌体系）。
    expect(body, contains('href="/download?token=${server.downloadToken}"'));
    // 路径二：WebDAV 连接凭据（Basic Auth 写凭据）直接展示，附一键复制。
    expect(body, contains(username));
    expect(body, contains(token));
    expect(body, contains('http://127.0.0.1:${server.port}/vaultly.kdbx'));
    expect(body, contains('class="copy"'));
    // KeePassium 添加远程位置的步骤说明完整。
    expect(body, contains('添加远程位置'));
    expect(body, contains('WebDAV'));
    // 自包含：无任何外部资源引用（断外网仍完整可用）。
    expect(body, isNot(contains('<link')));
    expect(body, isNot(contains('src="http')));
    expect(body, isNot(contains('href="http')));
  });

  test('引导页：无令牌 / 令牌不符一律 403 且不泄露页面与凭据', () async {
    final noToken = await request('GET', '/setup');
    expect(noToken.statusCode, 403);
    final wrongToken = await request('GET', '/setup?token=${'0' * 32}');
    expect(wrongToken.statusCode, 403);
    // 拒绝路径不得返回页面框架或任何凭据。
    final body = await utf8.decoder.bind(noToken).join();
    expect(body, isNot(contains('<!DOCTYPE')));
    expect(body, isNot(contains(username)));
    expect(body, isNot(contains(token)));
    // Basic Auth 令牌不能替代引导令牌（与下载端点同一令牌体系）。
    final withBasic = await request(
      'GET',
      '/setup',
      headers: {'Authorization': basicAuth(username, token)},
    );
    expect(withBasic.statusCode, 403);
  });

  test('引导页：仅支持 GET（其余方法 405）', () async {
    for (final method in ['PUT', 'PROPFIND', 'OPTIONS']) {
      final res = await request(
        method,
        '/setup?token=${server.downloadToken}',
        body: method == 'PUT' ? utf8.encode('x') : null,
      );
      expect(res.statusCode, 405, reason: method);
    }
  });

  test('引导页日志红线：查询参数、凭据与页面内容均不落入日志', () async {
    await request('GET', '/setup?token=${server.downloadToken}');
    final all = server.logLines.join('\n');
    expect(all, isNot(contains(server.downloadToken)));
    expect(all, isNot(contains(username)));
    expect(all, isNot(contains(token)));
    expect(all, isNot(contains('<!DOCTYPE')), reason: '页面内容不落入日志');
    expect(server.logLines, contains('GET setup -> 200'));
    for (final line in server.logLines) {
      expect(line, matches(RegExp(r'^\w+ [\w./-]* -> \d{3}$')));
      expect(line, isNot(contains('?')), reason: '日志只记路径不记查询参数');
    }
  });
}
