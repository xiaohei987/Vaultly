import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:shelf/shelf.dart' as shelf;
import 'package:shelf/shelf_io.dart' as shelf_io;

/// 托管文件更新回调结果。
///
/// 拒绝时区分锁定、版本冲突、文件无效和内部错误，供客户端与状态页恢复。
class WebDavPutOutcome {
  /// 接受并以 [newContent] 替换托管内容（合并 + 重导出结果）。
  const WebDavPutOutcome.accepted(this.newContent)
    : accepted = true,
      statusCode = 204,
      reason = null;

  /// 接受但保留 PUT 的内容原样托管。
  const WebDavPutOutcome.acceptAsIs()
    : accepted = true,
      statusCode = 204,
      reason = null,
      newContent = null;

  /// 拒绝本次写；兼容旧调用默认 412，编排层传入具体原因类别。
  const WebDavPutOutcome.rejected({this.statusCode = 412, this.reason})
    : accepted = false,
      newContent = null;

  final bool accepted;
  final int statusCode;
  final String? reason;

  /// 接受时的替换内容；null 表示保留 PUT 的内容原样。
  final Uint8List? newContent;
}

/// 最小 WebDAV 服务器（features/0007 / ADR 0011）。
///
/// 仅实现 KeePassium 打开 / 编辑 / 保存单文件所需的请求方法：
/// OPTIONS / PROPFIND / GET / HEAD / PUT。安全设计：
/// - Basic Auth：随机用户名 + 随机令牌（服务生命周期内内存持有，停止即弃；
///   跨重启复用的持久化副本由编排层存于加密库，changes/0028）；
/// - 扫码下载端点 `GET /download?token=…`（changes/0018）：免 Basic Auth，
///   凭独立下载令牌放行，响应带 `Content-Disposition: attachment`，
///   浏览器扫码后直接落盘下载托管 KDBX；
/// - 扫码配置引导页 `GET /setup?token=…`（changes/0024）：与下载端点同一
///   令牌体系（下载令牌放行），返回自包含 HTML 引导页（无任何外部资源
///   加载），一次扫码覆盖「下载库文件导入」与「WebDAV 持续同步配置」两条
///   路径。安全边界（changes/0024 已确认的产品权衡）：持有引导页链接即可
///   读出 Basic Auth 写凭据；缓解因素：凭据与令牌仅内存持有、停止即失效，
///   服务仅监听局域网、同网段才可达，凭据不落盘不入日志；
/// - ETag / If-Match 乐观并发：过期并发写以 412 拒绝；
/// - PUT 更新触发 [onPut] 回调（合并导入 → 重导出循环由编排层实现）；
/// - 日志只记方法 / 路径 / 状态码，绝不记录令牌、凭据或文件内容。
class WebDavServer {
  WebDavServer({this.fileName = 'vaultly.kdbx', Random? random})
    : _random = random ?? Random.secure();

  /// 对外呈现的文件名（客户端按该路径 GET / PUT）。
  final String fileName;

  final Random _random;

  /// 扫码下载路由路径（免 Basic Auth，凭查询参数下载令牌放行）。
  static const String downloadPath = 'download';

  /// 扫码配置引导页路由路径（免 Basic Auth，与下载端点同一令牌放行）。
  static const String setupPath = 'setup';

  HttpServer? _server;
  String _username = '';
  String _token = '';
  String _downloadToken = '';
  List<int> _content = const [];
  bool _hasContent = false;

  /// 运行状态。
  bool get isRunning => _server != null;

  /// 服务端口（未运行时为 null）。
  int? get port => _server?.port;

  /// 配对用户名（仅服务运行期有效）。
  String get username => _username;

  /// 配对令牌（仅服务运行期有效；调用方不得记录或持久化）。
  String get token => _token;

  /// 扫码下载令牌（仅服务运行期有效；与 Basic Auth 令牌独立，
  /// 调用方不得记录或持久化）。
  String get downloadToken => _downloadToken;

  /// 当前托管内容的 ETag（内容为空时 null）。
  String? get etag => _hasContent ? '"${sha256.convert(_content)}"' : null;

  /// 近期请求日志（方法 + 路径 + 状态码；测试与诊断用，无敏感内容）。
  final List<String> logLines = [];

  /// 诊断只传状态类别；不传凭据、查询参数或请求正文。
  void Function(String method, int status, String? reason)? onActivity;
  DateTime _modifiedAt = DateTime.now().toUtc();
  Future<void> _putQueue = Future<void>.value();
  int _generation = 0;

  /// PUT 更新回调：返回 [WebDavPutOutcome] 决定接受或拒绝。
  Future<WebDavPutOutcome> Function(Uint8List newContent)? onPut;

  /// 启动服务（绑定全部 IPv4 接口）。
  ///
  /// [port] 为绑定端口：0 表示由系统随机分配（既有行为）；编排层传入
  /// 持久化的稳定端口以保持 KeePass 客户端配置跨重启有效（changes/0028），
  /// 端口被占用时的顺延重试由编排层负责。预置 [downloadToken] 复用既有
  /// 下载令牌（扫码链接跨重启稳定）；缺省新生成。
  Future<void> start({
    required String username,
    required String token,
    Uint8List? initialContent,
    int port = 0,
    String? downloadToken,
  }) async {
    if (_server != null) {
      throw StateError('WebDAV 服务已在运行');
    }
    _username = username;
    _generation++;
    _token = token;
    _downloadToken = downloadToken ?? _generateToken();
    _hasContent = initialContent != null;
    if (initialContent != null) {
      _content = initialContent;
    }
    _modifiedAt = DateTime.now().toUtc();
    final generation = _generation;
    final server = await shelf_io.serve(
      _handler,
      InternetAddress.anyIPv4,
      port,
      shared: false,
    );
    if (generation != _generation) {
      await server.close(force: true);
      throw StateError('服务启动已取消');
    }
    _server = server;
  }

  /// 停止服务并清空会话凭据（含下载令牌）与托管内容。
  Future<void> stop() async {
    _generation++;
    final server = _server;
    _server = null;
    _username = '';
    _token = '';
    _downloadToken = '';
    _hasContent = false;
    _content = const [];
    _putQueue = Future<void>.value();
    if (server != null) {
      await server.close(force: true);
    }
  }

  /// 替换托管内容（库变更自动重导出用）。
  ///
  /// ETag 随内容哈希自动更新；未运行时安全 no-op（服务已停即无托管语义）。
  void updateContent(Uint8List content) {
    if (_server == null) {
      return;
    }
    if (_hasContent && etagOf(content) == etag) return;
    _content = content;
    _modifiedAt = DateTime.now().toUtc();
    _hasContent = true;
  }

  Future<shelf.Response> _handler(shelf.Request request) async {
    final generation = _generation;
    _DavStatus status;
    try {
      status = await _dispatch(request);
    } on Object catch (_) {
      status = const _DavStatus(500, reason: '同步处理失败，请重试');
    }
    if (generation != _generation) return shelf.Response(503);
    logLines.add('${request.method} ${request.url.path} -> ${status.code}');
    if (logLines.length > 200) {
      logLines.removeRange(0, logLines.length - 200);
    }
    onActivity?.call(request.method, status.code, status.reason);
    return shelf.Response(
      status.code,
      body: status.body ?? status.reason ?? '',
      headers: status.headers,
    );
  }

  Future<_DavStatus> _dispatch(shelf.Request request) async {
    // 扫码下载 / 引导页路由先于 Basic Auth 判定：仅凭查询参数下载令牌放行
    // （changes/0018 / 0024；KeePassium 的 WebDAV 通道路径不含该路由，互不影响）。
    if (request.url.path == downloadPath) {
      return _download(request);
    }
    if (request.url.path == setupPath) {
      return _setup(request);
    }

    // 其余请求一律先过 Basic Auth。
    final header = request.headers['authorization'];
    if (!_checkAuth(header)) {
      return _DavStatus(
        401,
        headers: {'WWW-Authenticate': 'Basic realm="vaultly"'},
      );
    }

    if (request.url.path.isNotEmpty && request.url.path != fileName) {
      return const _DavStatus(404);
    }

    switch (request.method) {
      case 'OPTIONS':
        return _DavStatus(
          200,
          headers: {'Allow': 'OPTIONS, GET, HEAD, PUT, PROPFIND', 'DAV': '1'},
        );
      case 'PROPFIND':
        return _propfind(request);
      case 'GET':
        return _get(withBody: true);
      case 'HEAD':
        return _get(withBody: false);
      case 'PUT':
        if (request.url.path != fileName) return const _DavStatus(405);
        final generation = _generation;
        final task = _putQueue.then((_) => _put(request, generation));
        _putQueue = task.then((_) {}, onError: (Object _) {});
        return task;
      default:
        return _DavStatus(
          405,
          headers: {'Allow': 'OPTIONS, GET, HEAD, PUT, PROPFIND'},
        );
    }
  }

  bool _checkAuth(String? header) {
    if (header == null || !header.startsWith('Basic ')) {
      return false;
    }
    final encoded = header.substring(6).trim();
    List<int> decoded;
    try {
      decoded = base64Decode(encoded);
    } on FormatException {
      return false;
    }
    final text = utf8.decode(decoded, allowMalformed: true);
    final sep = text.indexOf(':');
    if (sep < 0) {
      return false;
    }
    final user = text.substring(0, sep);
    final pass = text.substring(sep + 1);
    return _constantTimeEquals(user, _username) &&
        _constantTimeEquals(pass, _token);
  }

  /// 扫码下载处理（changes/0018）：无令牌或令牌不符一律拒绝（403）；
  /// 命中时以 attachment 响应直传托管字节，浏览器扫码后直接落盘下载。
  _DavStatus _download(shelf.Request request) {
    if (request.method != 'GET') {
      return const _DavStatus(405, headers: {'Allow': 'GET'});
    }
    final provided = request.url.queryParameters['token'] ?? '';
    if (_downloadToken.isEmpty ||
        !_constantTimeEquals(provided, _downloadToken)) {
      return const _DavStatus(403);
    }
    if (!_hasContent) {
      return const _DavStatus(404);
    }
    // 二进制内容直传字节（KDBX 密文非文本，不得经字符串编码转换）。
    return _DavStatus(
      200,
      body: _content,
      headers: {
        'Content-Type': 'application/octet-stream',
        'Content-Disposition': 'attachment; filename="$fileName"',
        'ETag': etagOf(_content),
        'Accept-Ranges': 'none',
      },
    );
  }

  /// 扫码配置引导页处理（changes/0024）：无令牌或令牌不符一律拒绝（403）
  /// 且响应体为空不泄露任何内容；命中时返回自包含 HTML 引导页（无任何外部
  /// 资源加载，断外网仍完整可用），凭据即时渲染、不落任何日志。
  _DavStatus _setup(shelf.Request request) {
    if (request.method != 'GET') {
      return const _DavStatus(405, headers: {'Allow': 'GET'});
    }
    final provided = request.url.queryParameters['token'] ?? '';
    if (_downloadToken.isEmpty ||
        !_constantTimeEquals(provided, _downloadToken)) {
      return const _DavStatus(403);
    }
    return _DavStatus(
      200,
      body: _setupPageHtml(_originOf(request)),
      headers: {
        'Content-Type': 'text/html; charset=utf-8',
        'Cache-Control': 'no-store',
      },
    );
  }

  /// 请求来源 origin（`http://IP:端口`）：引导页展示的地址与扫码入口一致，
  /// 用户扫到哪个 IP 就按哪个 IP 配置。请求异常时回退 Host 头。
  String _originOf(shelf.Request request) {
    try {
      return request.requestedUri.origin;
    } on Object catch (_) {
      final host = request.headers['host'];
      if (host != null && host.isNotEmpty) {
        return 'http://$host';
      }
      return 'http://localhost:${_server?.port ?? 0}';
    }
  }

  /// 构造引导页 HTML（changes/0024）：样式与脚本全部内嵌、按钮与文案静态
  /// 内嵌，仅凭据与链接为动态值（HTML 转义后嵌入属性，不进脚本字面量）。
  String _setupPageHtml(String origin) {
    final fileUrl = _escapeHtml('$origin/$fileName');
    final downloadHref = _escapeHtml('/$downloadPath?token=$_downloadToken');
    final username = _escapeHtml(_username);
    final token = _escapeHtml(_token);
    return '''
<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="referrer" content="no-referrer">
<title>Vaultly 局域网同步配置</title>
<style>
  body { font-family: -apple-system, "PingFang SC", "Noto Sans CJK SC", sans-serif;
         margin: 0; padding: 16px; background: #f5f5f7; color: #1d1d1f; }
  main { max-width: 560px; margin: 0 auto; }
  h1 { font-size: 22px; margin: 8px 0 4px; }
  .sub { color: #6e6e73; font-size: 14px; margin: 0 0 16px; }
  section { background: #fff; border-radius: 12px; padding: 16px; margin-bottom: 14px; }
  h2 { font-size: 17px; margin: 0 0 8px; }
  p, li { font-size: 14px; line-height: 1.6; margin: 6px 0; }
  ol { padding-left: 20px; margin: 6px 0; }
  .btn { display: inline-block; background: #0a84ff; color: #fff; text-decoration: none;
         padding: 10px 18px; border-radius: 10px; font-size: 15px; font-weight: 600; }
  .row { display: flex; align-items: center; gap: 8px; margin: 8px 0; }
  .row label { flex: 0 0 72px; font-size: 13px; color: #6e6e73; }
  .row input { flex: 1; min-width: 0; font-size: 13px; padding: 8px;
               border: 1px solid #d2d2d7; border-radius: 8px; background: #f5f5f7; }
  .row button { flex: 0 0 auto; font-size: 13px; padding: 8px 12px; border: 0;
                border-radius: 8px; background: #e8e8ed; color: #1d1d1f; }
  .warn { color: #b25000; font-size: 13px; }
  footer { text-align: center; color: #86868b; font-size: 12px; }
</style>
</head>
<body>
<main>
  <h1>Vaultly 局域网同步</h1>
  <p class="sub">本页由 Vaultly 生成，仅在服务运行期间可访问；停止同步期间凭据保留，重新开启后继续有效，修改库密码后凭据将更换。</p>

  <section>
    <h2>方式一 · 一次性导入</h2>
    <p>点击按钮直接下载托管库文件（$fileName），在「文件」App 中用
       KeePassium「打开数据库」选取导入，打开时输入库密码。</p>
    <p class="warn">这是独立副本，不会回传新增、修改或删除。持续同步请使用下方 WebDAV 远程位置。</p>
    <a class="btn" href="$downloadHref">下载库文件</a>
  </section>

  <section>
    <h2>方式二 · 持续同步（推荐）</h2>
    <p>在 KeePassium 中添加 WebDAV 远程位置，照下表填写（每行可一键复制）：</p>
    <div class="row"><label>服务器地址</label><input readonly value="$fileUrl"><button type="button" class="copy">复制</button></div>
    <div class="row"><label>用户名</label><input readonly value="$username"><button type="button" class="copy">复制</button></div>
    <div class="row"><label>令牌</label><input readonly value="$token"><button type="button" class="copy">复制</button></div>
    <ol>
      <li>打开 KeePassium，选择「打开数据库」→「添加远程位置」；</li>
      <li>类型选择 WebDAV，粘贴上方服务器地址、用户名与令牌；</li>
      <li>首次连接 iOS 会请求「本地网络」权限，请选择允许；</li>
      <li>连接后选择库文件并输入库密码即可打开；此后 KeePassium 编辑保存会
          自动合并回 Vaultly，Vaultly 侧变更也会自动更新托管文件，在
          KeePassium 中刷新即可取到最新。</li>
    </ol>
  </section>

  <section>
    <p class="warn">⚠️ 本页包含库的写入凭据，请勿截图、转发或投屏；离开时请关闭本页。</p>
  </section>

  <section>
    <h2>连接与保存排查</h2>
    <p>Shadowrocket 全局代理下，请在当前配置的「通用 → TUN 旁路路由」中
       为本页地址栏中的服务器 IP 添加单地址旁路（IP/32），保存并重新连接代理。
       各版本入口可能不同；只添加 DIRECT 规则在全局代理下可能不生效。</p>
    <p>若仍无法连接，临时断开代理作对照，并检查 iPhone 的局域网访问权限。
       Vaultly 地址改变后，请更新 KeePassium 的 WebDAV 远程地址。</p>
    <p>Vaultly 锁定时拒绝保存，请先解锁再在 KeePassium 重试。
       保存冲突时先保留本地改动，查看 Vaultly「数据同步状态」。
       服务器发生真实变更时，KeePassium 仍可能要求重新加载或处理冲突。</p>
  </section>
  <footer>Vaultly · 局域网同步配置引导页</footer>
</main>
<script>
(function () {
  var buttons = document.querySelectorAll('button.copy');
  for (var i = 0; i < buttons.length; i++) {
    buttons[i].addEventListener('click', function () {
      var btn = this;
      var input = btn.parentNode.querySelector('input');
      var value = input.value;
      var done = function () {
        btn.textContent = '已复制';
        setTimeout(function () { btn.textContent = '复制'; }, 1500);
      };
      var fallback = function () {
        input.focus();
        input.select();
        try {
          if (document.execCommand('copy')) { done(); return; }
        } catch (e) {}
        input.setSelectionRange(0, value.length);
      };
      if (navigator.clipboard && window.isSecureContext) {
        navigator.clipboard.writeText(value).then(done, fallback);
      } else {
        fallback();
      }
    });
  }
})();
</script>
</body>
</html>''';
  }

  /// HTML 转义（凭据 / 链接嵌入属性时防注入；凭据为服务自生成随机值，
  /// 此为纵深防御）。
  static String _escapeHtml(String s) => s
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&#39;');

  String _generateToken() {
    final values = List<int>.generate(16, (_) => _random.nextInt(256));
    return values.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  /// 常数时间字符串比较（防时序侧信道比对凭据）。
  static bool _constantTimeEquals(String a, String b) {
    var diff = a.length ^ b.length;
    for (var i = 0; i < a.length && i < b.length; i++) {
      diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return diff == 0;
  }

  Future<_DavStatus> _propfind(shelf.Request request) async {
    final depth = request.headers['depth'] ?? '1';
    if (!_hasContent) {
      return const _DavStatus(404);
    }
    final etag = etagOf(_content);
    final lastModified = HttpDate.format(_modifiedAt);
    String escape(String s) => s
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;');
    final fileProps = _filePropsXml(
      fileName,
      _content.length,
      etag,
      lastModified,
      escape,
    );

    const rootProps =
        '<D:response><D:href>/</D:href><D:propstat><D:prop>'
        '<D:resourcetype><D:collection/></D:resourcetype>'
        '</D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>';
    // 文件只返回文件属性；集合 Depth 0 不包含子文件。
    final props = request.url.path == fileName
        ? fileProps
        : depth == '0'
        ? rootProps
        : '$rootProps$fileProps';
    final body =
        '<?xml version="1.0" encoding="utf-8"?>'
        '<D:multistatus xmlns:D="DAV:">$props</D:multistatus>';
    return _DavStatus(
      207,
      body: body,
      headers: {'Content-Type': 'application/xml; charset=utf-8'},
    );
  }

  _DavStatus _get({required bool withBody}) {
    if (!_hasContent) {
      return const _DavStatus(404);
    }
    // 二进制内容直传字节（KDBX 密文非文本，不得经字符串编码转换）。
    return _DavStatus(
      200,
      body: withBody ? _content : null,
      headers: {
        'Content-Type': 'application/octet-stream',
        'ETag': etagOf(_content),
        'Last-Modified': HttpDate.format(_modifiedAt),
        'Content-Length': '${_content.length}',
        'Cache-Control': 'no-cache',
        'Accept-Ranges': 'none',
      },
    );
  }

  Future<_DavStatus> _put(shelf.Request request, int generation) async {
    if (generation != _generation || !isRunning) return const _DavStatus(503);
    const maxBytes = 64 * 1024 * 1024;
    var size = 0;
    final BytesBuilder body;
    try {
      body = await request
          .read()
          .fold<BytesBuilder>(BytesBuilder(), (b, chunk) {
            size += chunk.length;
            if (size > maxBytes) throw const FormatException('上传超出限制');
            return b..add(chunk);
          })
          .timeout(const Duration(seconds: 30));
    } on FormatException catch (_) {
      return const _DavStatus(413, reason: '上传文件超过 64 MiB 限制');
    } on TimeoutException catch (_) {
      return const _DavStatus(408, reason: '接收上传超时，请重试');
    }
    final previousEtag = etag;
    final newContent = body.takeBytes();
    if (generation != _generation || !isRunning) return const _DavStatus(503);

    // If-Match 乐观并发：携带的 ETag 与当前不符 → 412 拒绝过期写。
    final ifMatch = request.headers['if-match'];
    if (_hasContent && ifMatch != null && ifMatch != etagOf(_content)) {
      return _DavStatus(
        412,
        reason: '远端版本已变化，请重新加载后重试',
        headers: {'ETag': etagOf(_content)},
      );
    }

    // 回调负责安全合并，返回具体失败类别或应托管的内容。
    final callback = onPut;
    if (callback != null) {
      final outcome = await callback(newContent);
      if (generation != _generation || !isRunning) return const _DavStatus(503);
      if (!outcome.accepted) {
        return _DavStatus(
          outcome.statusCode,
          reason: outcome.reason,
          body: outcome.reason,
          headers: _hasContent ? {'ETag': etagOf(_content)} : const {},
        );
      }
      final replacement = outcome.newContent;
      if (replacement != null) {
        _content = replacement;
      } else {
        _content = newContent;
      }
    } else {
      _content = newContent;
    }
    _hasContent = true;
    if (etag != previousEtag) _modifiedAt = DateTime.now().toUtc();
    return _DavStatus(204, headers: {'ETag': etagOf(_content)});
  }

  static String etagOf(List<int> content) => '"${sha256.convert(content)}"';

  static String _filePropsXml(
    String name,
    int length,
    String etag,
    String lastModified,
    String Function(String) escape,
  ) {
    return '<D:response><D:href>/${escape(name)}</D:href>'
        '<D:propstat><D:prop>'
        '<D:displayname>${escape(name)}</D:displayname>'
        '<D:resourcetype/>'
        '<D:getcontentlength>$length</D:getcontentlength>'
        '<D:getetag>${escape(etag)}</D:getetag>'
        '<D:getlastmodified>${escape(lastModified)}</D:getlastmodified>'
        '<D:getcontenttype>application/octet-stream</D:getcontenttype>'
        '</D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat>'
        '</D:response>';
  }
}

/// 内部响应载体（状态码 + 可选体 + 头）。body 可为 `String` 或 `List<int>`。
class _DavStatus {
  const _DavStatus(
    this.code, {
    this.body,
    this.headers = const {},
    this.reason,
  });
  final int code;
  final Object? body;
  final Map<String, String> headers;
  final String? reason;
}
