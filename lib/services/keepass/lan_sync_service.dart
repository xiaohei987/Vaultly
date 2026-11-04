import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'brand_icon_codec.dart';
import 'kdbx_export_service.dart';
import 'kdbx_import_service.dart';
import 'webdav_server.dart';
import '../vault_repository.dart';

/// 局域网同步编排服务（features/0007，ADR 0011「局域网同步通道设计」）。
///
/// 职责：开启时以 KeePass 库密码把当前库导出并托管到内置 WebDAV 服务；
/// 检测到托管文件被 PUT 更新时自动「合并导入 → 重导出」覆盖托管文件
/// （Vaultly 中心副本语义）；库自身变更时防抖重导出托管副本，使 KeePass
/// 侧刷新即可取到最新数据；手动关闭或应用退出（进程结束）即停止并丢弃
/// 会话凭据。锁库不停服（changes/0026）：托管副本仍可达（仅密文），库
/// 锁定期间写入被拒绝，解锁后经 [rebind] 重绑仓库自动恢复同步。
///
/// 密钥纪律：
/// - 库密码仅随运行中的服务持有于内存，停止即丢弃，不落盘不入日志；
/// - WebDAV 令牌在服务内仅内存持有，停止即从服务丢弃；跨重启复用的
///   持久化副本存于加密库（changes/0028 / ADR 0012），由编排层读写；
/// - 任何错误消息不含密码、令牌或条目明文。
class LanSyncService {
  LanSyncService({
    KdbxExportService? exportService,
    KdbxImportService? importService,
    WebDavServer? server,
    Random? random,
    Duration? reexportDebounce,
  })  : _exportService =
            exportService ?? KdbxExportService(brandCodec: BrandIconCodec()),
        _importService = importService ?? KdbxImportService(),
        _server = server ?? WebDavServer(),
        _random = random ?? Random.secure(),
        reexportDebounce = reexportDebounce ?? defaultReexportDebounce;

  /// 对外呈现的托管文件名（客户端按该路径 GET / PUT）。
  static const String hostedFileName = 'vaultly.kdbx';

  /// 默认服务端口（changes/0028）：重启后复用同一端口与令牌，KeePass 客户端
  /// 已配置的远程位置无需重新添加；被占用时由 [start] 自 preferredPort 起
  /// 顺延重试，实际绑定端口由调用方回写持久化。
  static const int defaultPort = 41000;

  /// 端口冲突时顺延重试的候选数量（含首选端口）。
  static const int portCandidates = 10;

  /// 库变更重导出的默认防抖时长（连续变更合并为一次导出）。
  static const Duration defaultReexportDebounce = Duration(milliseconds: 500);

  final KdbxExportService _exportService;
  final KdbxImportService _importService;
  final WebDavServer _server;
  final Random _random;

  /// 库变更防抖时长（测试可注入 0 以立即触发）。
  final Duration reexportDebounce;

  VaultRepository? _repository;
  String? _libraryPassword;

  /// 服务运行期持有的库密码（changes/0027：编排层在换库重绑后据此回写
  /// 库内凭据，保持「启用中 ⟹ 库内凭据可用」的一致性）。仅内存持有，
  /// 停止即弃；不得写入日志或任何持久化文件（库内凭据落盘走 repository）。
  String? get libraryPassword => _libraryPassword;

  /// 服务开启时探测的局域网地址（缓存供同步读取）。
  String? _lanAddress;

  /// 合并循环串行化：PUT 风暴下逐个处理，避免并发改库。
  Future<void> _mergeQueue = Future<void>.value();

  /// 库变更防抖定时器（重导出托管副本）。
  Timer? _reexportTimer;

  /// 库变更流订阅；服务运行期持有，停止即取消。
  StreamSubscription<VaultSnapshot>? _changeSub;

  /// 已托管内容对应的库数据指纹。KDBX 导出含随机盐与 IV，同一数据两次
  /// 导出字节必不同，不能以导出字节判断「内容是否已托管」；改以导出前的
  /// 数据快照指纹对齐，判断「是否有未导出的变更」。
  String? _exportedFingerprint;

  /// 服务运行中。
  bool get isRunning => _server.isRunning;

  /// 服务端口（未运行时 null）。
  int? get port => _server.port;

  /// 配对用户名。
  String get username => _server.username;

  /// 配对令牌（仅运行期有效；不得记录或持久化）。
  String get token => _server.token;

  /// 扫码下载令牌（仅运行期有效；与 [token] 相互独立，
  /// 不得记录或持久化；changes/0018）。
  String get downloadToken => _server.downloadToken;

  /// 服务地址（`http://IP:端口/vaultly.kdbx`；未运行时 null）。
  String? get serviceAddress {
    final p = _server.port;
    if (p == null) {
      return null;
    }
    return 'http://${_lanAddress ?? '127.0.0.1'}:$p/$hostedFileName';
  }

  /// 扫码下载链接（`http://IP:端口/download?token=…`；未运行时 null）。
  ///
  /// 编码引导页内的「下载库文件」按钮（changes/0024 路径一）；令牌随服务
  /// 会话生命周期，停止即失效。
  String? get downloadUrl {
    final p = _server.port;
    if (p == null || _server.downloadToken.isEmpty) {
      return null;
    }
    return 'http://${_lanAddress ?? '127.0.0.1'}:$p/'
        '${WebDavServer.downloadPath}?token=${_server.downloadToken}';
  }

  /// 扫码配置引导页链接（`http://IP:端口/setup?token=…`；未运行时 null）。
  ///
  /// 二维码编码该链接（changes/0024）：系统相机扫码打开自包含引导页，一次
  /// 覆盖「下载库文件导入」与「WebDAV 持续同步配置」两条路径；凭下载令牌
  /// 放行（与 [downloadUrl] 同一令牌体系），页面内展示 Basic Auth 写凭据，
  /// 令牌随服务会话生命周期，停止即失效。
  String? get setupUrl {
    final p = _server.port;
    if (p == null || _server.downloadToken.isEmpty) {
      return null;
    }
    return 'http://${_lanAddress ?? '127.0.0.1'}:$p/'
        '${WebDavServer.setupPath}?token=${_server.downloadToken}';
  }

  /// 托管文件当前 ETag（供编排层判断内容变化）。
  String? get etag => _server.etag;

  /// 本机局域网 IPv4 地址探测（非回环；优先 wlan / en 接口）。
  static Future<String?> _probeLanAddress() async {
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      String? fallback;
      for (final itf in interfaces) {
        final name = itf.name.toLowerCase();
        final preferred = name.startsWith('wlan') || name.startsWith('en');
        for (final addr in itf.addresses) {
          if (preferred) {
            return addr.address;
          }
          fallback ??= addr.address;
        }
      }
      return fallback;
    } on Object catch (_) {
      return null;
    }
  }

  /// 服务器（供测试与页面检查凭据 / 日志）。
  WebDavServer get server => _server;

  /// 开启服务：导出当前库 → 托管到 WebDAV。
  ///
  /// [libraryPassword] 为 KeePass 库密码（与既有导出一致；仅内存持有，
  /// 停止即弃）。[sessionToken] / [downloadToken] 传入持久化的会话凭据以
  /// 跨重启复用（缺省新生成，changes/0028）；[preferredPort] 为首选绑定
  /// 端口（0 = 系统随机，测试用），被占用时自该端口起顺延重试
  /// （[portCandidates] 个候选），全部失败抛原 SocketException。
  /// 库未解锁或服务已在运行时抛错。
  Future<void> start({
    required VaultRepository repository,
    required String libraryPassword,
    String? sessionToken,
    String? downloadToken,
    int preferredPort = 0,
  }) async {
    if (_server.isRunning) {
      throw StateError('局域网同步已在运行');
    }
    if (!repository.isUnlocked) {
      throw StateError('账号库未解锁');
    }
    final snapshot = repository.allData();
    final bytes = await _exportService.exportKdbx(
      data: snapshot,
      libraryPassword: libraryPassword,
    );
    _exportedFingerprint = _fingerprintOf(snapshot);
    _lanAddress = await _probeLanAddress();
    _repository = repository;
    _libraryPassword = libraryPassword;
    _server.onPut = _onPut;
    final candidates = preferredPort > 0
        ? [for (var i = 0; i < portCandidates; i++) preferredPort + i]
        : const [0];
    var bound = false;
    Object error = StateError('端口绑定失败');
    for (final candidate in candidates) {
      try {
        await _server.start(
          username: 'vaultly',
          token: sessionToken ?? _generateToken(),
          initialContent: bytes,
          port: candidate,
          downloadToken: downloadToken,
        );
        bound = true;
        break;
      } on SocketException catch (e) {
        // 端口被占用：清理半初始化状态（凭据字段随 stop 复位）后顺延重试。
        error = e;
        await _server.stop();
      }
    }
    if (!bound) {
      _server.onPut = null;
      _repository = null;
      _libraryPassword = null;
      _exportedFingerprint = null;
      _lanAddress = null;
      throw error;
    }
    // 订阅库变更广播流：本机增删改后防抖重导出托管副本（changes/0023）。
    _changeSub = repository.stream.listen((_) => _scheduleReexport());
  }

  /// 解锁 / 建库后重绑仓库实例并恢复变更监听（changes/0026 锁库保持运行）。
  ///
  /// 解锁会话以新 [VaultRepository] 实例重建（旧实例随解锁释放），服务
  /// 必须换绑才能继续感知库变更；重绑后按数据指纹校准托管副本（与已托管
  /// 快照一致则 no-op，有差异则重导出，如恢复备份换库场景）。服务未运行
  /// 或库未解锁时为 no-op；运行中被锁定的旧实例因 DEK 已清，期间的 PUT
  /// 合并与重导出已被既有守卫自然拒绝，无需在此额外处理。
  Future<void> rebind(VaultRepository repository) async {
    if (!_server.isRunning || !repository.isUnlocked) {
      return;
    }
    _repository = repository;
    await _changeSub?.cancel();
    _changeSub = repository.stream.listen((_) => _scheduleReexport());
    _scheduleReexport();
  }

  /// 停止服务：取消变更监听、关端口、丢弃托管内容与库密码（生命周期：
  /// 手动关 / 应用退出；锁库不停服，解锁后经 [rebind] 自动恢复）。
  Future<void> stop() async {
    _reexportTimer?.cancel();
    _reexportTimer = null;
    await _changeSub?.cancel();
    _changeSub = null;
    _server.onPut = null;
    await _server.stop();
    _repository = null;
    _libraryPassword = null;
    _lanAddress = null;
    _exportedFingerprint = null;
    _mergeQueue = Future<void>.value();
  }

  /// 全量库数据指纹（确定性序列化哈希，用于变更判据）。
  static String _fingerprintOf(FullVaultData data) {
    return sha256.convert(utf8.encode(jsonEncode({
      'entries': [for (final e in data.entries) e.toJson()],
      'categories': [for (final c in data.categories) c.toJson()],
      'tags': [for (final t in data.tags) t.toJson()],
      'history': [for (final h in data.history) h.toJson()],
    }))).toString();
  }

  /// PUT 更新处理：合并导入 → 重导出 → 返回替换内容。
  ///
  /// 拒绝条件（以 412 告知客户端重取）：库密码与托管内容不一致、解析失败、
  /// 或库已锁定。所有失败不外泄任何敏感信息。
  Future<WebDavPutOutcome> _onPut(Uint8List newContent) {
    final previous = _mergeQueue;
    final task = previous.then((_) => _doMerge(newContent));
    // 队列吞掉异常避免悬空 Future 报错；调用方（服务器）已拿到 task 结果。
    _mergeQueue = task.then((_) {}, onError: (Object _) {});
    return task;
  }

  Future<WebDavPutOutcome> _doMerge(
    Uint8List newContent,
  ) async {
    final repository = _repository;
    final libraryPassword = _libraryPassword;
    if (repository == null ||
        libraryPassword == null ||
        !repository.isUnlocked) {
      return const WebDavPutOutcome.rejected();
    }
    try {
      final data = await _importService.parse(newContent, libraryPassword);
      await _importService.mergeInto(data: data, repo: repository);
    } on KdbxImportException catch (_) {
      // 库密码不一致或内容损坏：拒绝写，保留服务端当前版本。
      return const WebDavPutOutcome.rejected();
    }
    try {
      final snapshot = repository.allData();
      final fingerprint = _fingerprintOf(snapshot);
      final merged = await _exportService.exportKdbx(
        data: snapshot,
        libraryPassword: libraryPassword,
      );
      _exportedFingerprint = fingerprint;
      return WebDavPutOutcome.accepted(merged);
    } on Object catch (_) {
      // 重导出失败：合并已生效，PUT 内容原样托管。
      return const WebDavPutOutcome.acceptAsIs();
    }
  }

  /// 库变更 → 防抖重导出托管副本（changes/0023）。
  ///
  /// 防抖到期后把重导出排入 [_mergeQueue] 与 PUT 合并串行化，避免交错；
  /// 合并路径自身的广播亦走此处，但合并重导出已对齐数据指纹，
  /// 后续触发即为 no-op。
  void _scheduleReexport() {
    _reexportTimer?.cancel();
    _reexportTimer = Timer(reexportDebounce, () {
      final previous = _mergeQueue;
      final task = previous.then((_) => _reexportHosted());
      // 队列吞掉异常避免悬空 Future 报错。
      _mergeQueue = task.then((_) {}, onError: (Object _) {});
    });
  }

  /// 以当前库状态重导出并替换托管内容；数据与已托管快照一致（如合并路径
  /// 自身的广播）或导出失败时静默跳过（不外泄任何敏感信息）。
  Future<void> _reexportHosted() async {
    final repository = _repository;
    final libraryPassword = _libraryPassword;
    if (repository == null ||
        libraryPassword == null ||
        !repository.isUnlocked) {
      return;
    }
    final snapshot = repository.allData();
    final fingerprint = _fingerprintOf(snapshot);
    if (fingerprint == _exportedFingerprint) {
      return;
    }
    try {
      final merged = await _exportService.exportKdbx(
        data: snapshot,
        libraryPassword: libraryPassword,
      );
      _server.updateContent(merged);
      _exportedFingerprint = fingerprint;
    } on Object catch (_) {
      // 导出失败（锁库竞态等）：跳过本次，指纹未对齐，下次变更再触发。
    }
  }

  /// 生成 32 位十六进制会话令牌（密码学随机）。
  String _generateToken() {
    final values = List<int>.generate(16, (_) => _random.nextInt(256));
    return values.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }
}
