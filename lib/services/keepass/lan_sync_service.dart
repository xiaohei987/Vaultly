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
import '../../models/lan_sync_models.dart';

/// 局域网同步编排服务（features/0007，ADR 0011「局域网同步通道设计」）。
///
/// 职责：开启时以 KeePass 库密码把当前库导出并托管到内置 WebDAV 服务；
/// 接收 PUT 后安全合并；相同内容保留客户端字节，有服务端差异才重导出。
/// 删除只认标准删除证据，同秒不同内容保留冲突供选择（ADR 0016）。
/// 库自身变更时防抖重导出托管副本，使 KeePass
/// 侧刷新即可取到最新数据；手动关闭或应用退出（进程结束）即停止并丢弃
/// 会话凭据。锁库不停服（changes/0026）：托管副本仍可达（仅密文），库
/// 锁定期间写入被拒绝，解锁后经 [rebind] 重绑仓库自动恢复同步。
///
/// 密钥纪律：
/// - 服务内的库密码停止即丢弃；自动恢复凭据由编排层随账号库加密保存；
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
    Future<List<String>> Function()? addressProbe,
  }) : _exportService =
           exportService ?? KdbxExportService(brandCodec: BrandIconCodec()),
       _importService = importService ?? KdbxImportService(),
       _server = server ?? WebDavServer(),
       _random = random ?? Random.secure(),
       _addressProbe = addressProbe ?? probeLanAddresses,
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
  final Future<List<String>> Function() _addressProbe;
  final _events = StreamController<void>.broadcast();
  Stream<void> get events => _events.stream;
  Timer? _addressTimer;
  List<String> _addresses = [];
  List<String> get addresses => List.unmodifiable(_addresses);
  int _generation = 0;
  bool _starting = false;
  bool _addressChanged = false;
  DateTime? _lastRequest;
  DateTime? _lastSuccess;
  KdbxMergeResult? _lastResult;
  String? _error;

  LanSyncProgress get progress => LanSyncProgress(
    lastRequest: _lastRequest,
    lastSuccess: _lastSuccess,
    added: _lastResult?.added ?? 0,
    updated: _lastResult?.updated ?? 0,
    deleted: _lastResult?.deleted ?? 0,
    pending: _repository?.pendingLanSyncUploads.length ?? 0,
    error: _repository != null && !_repository!.isUnlocked
        ? '账号库已锁定，请解锁 Vaultly 后在 KeePassium 重试保存'
        : _error,
    addressChanged: _addressChanged,
  );

  void _notify() {
    if (!_events.isClosed) _events.add(null);
  }

  Future<void> dispose() async {
    await stop();
    await _events.close();
  }

  void _activity(String method, int status, String? reason) {
    _lastRequest = DateTime.now();
    if (status >= 400 && status != 401) {
      _error = reason ?? '请求失败（$status），请检查连接后重试';
    }
    _notify();
  }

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
    if (p == null || _lanAddress == null) {
      return null;
    }
    return 'http://$_lanAddress:$p/$hostedFileName';
  }

  /// 扫码下载链接（`http://IP:端口/download?token=…`；未运行时 null）。
  ///
  /// 编码引导页内的「下载库文件」按钮（changes/0024 路径一）；令牌随服务
  /// 会话生命周期，停止即失效。
  String? get downloadUrl {
    final p = _server.port;
    if (p == null || _lanAddress == null || _server.downloadToken.isEmpty) {
      return null;
    }
    return 'http://$_lanAddress:$p/'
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
    if (p == null || _lanAddress == null || _server.downloadToken.isEmpty) {
      return null;
    }
    return 'http://$_lanAddress:$p/'
        '${WebDavServer.setupPath}?token=${_server.downloadToken}';
  }

  /// 托管文件当前 ETag（供编排层判断内容变化）。
  String? get etag => _server.etag;

  /// 排除虚拟网卡和不可路由地址；物理 Wi-Fi / 以太网优先。
  static Future<List<String>> probeLanAddresses() async {
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      interfaces.sort(
        (a, b) =>
            _interfacePriority(a.name).compareTo(_interfacePriority(b.name)),
      );
      return {
        for (final itf in interfaces)
          if (_interfacePriority(itf.name) < 2)
            for (final addr in itf.addresses)
              if (usableLanAddress(addr.address)) addr.address,
      }.toList();
    } on Object catch (_) {
      return [];
    }
  }

  static int _interfacePriority(String value) {
    final name = value.toLowerCase();
    if (RegExp(
      r'vpn|tun|tap|virtual|vmware|vbox|hyper-v|docker|tailscale|zerotier|loopback|bluetooth',
    ).hasMatch(name)) {
      return 2;
    }
    if (RegExp(r'^wlan|^en|wi-fi|wifi|ethernet|以太网|无线').hasMatch(name)) {
      return 0;
    }
    return 1;
  }

  static bool usableLanAddress(String value) {
    final bytes = InternetAddress.tryParse(value)?.rawAddress;
    return bytes != null &&
        bytes.length == 4 &&
        bytes[0] > 0 &&
        bytes[0] != 127 &&
        bytes[0] < 224 &&
        !(bytes[0] == 169 && bytes[1] == 254);
  }

  /// 网络切换不轮换凭据；旧地址不可用时提醒客户端重新配置远程地址。
  Future<void> refreshAddresses() async {
    final generation = _generation;
    final values = await _addressProbe();
    if (generation != _generation) return;
    final before = _lanAddress;
    _addresses = values;
    if (!values.contains(_lanAddress)) {
      _lanAddress = values.isEmpty ? null : values.first;
    }
    if (before != null && before != _lanAddress) _addressChanged = true;
    _notify();
  }

  void selectAddress(String address) {
    if (!_addresses.contains(address)) return;
    if (_lanAddress != address) _addressChanged = true;
    _lanAddress = address;
    _notify();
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
    if (_server.isRunning || _starting) {
      throw StateError('局域网同步已在运行');
    }
    if (!repository.isUnlocked) {
      throw StateError('账号库未解锁');
    }
    _starting = true;
    final generation = ++_generation;
    try {
      final snapshot = repository.allData();
      final bytes = await _exportService.exportKdbx(
        data: snapshot,
        libraryPassword: libraryPassword,
      );
      _exportedFingerprint = _fingerprintOf(snapshot);
      await refreshAddresses();
      if (generation != _generation || !repository.isUnlocked) {
        throw StateError('同步启动已取消');
      }
      _repository = repository;
      _libraryPassword = libraryPassword;
      _server.onPut = _onPut;
      _server.onActivity = _activity;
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
          if (generation != _generation) {
            await _server.stop();
            throw StateError('同步启动已取消');
          }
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
      _addressTimer = Timer.periodic(const Duration(seconds: 10), (_) {
        unawaited(refreshAddresses());
      });
      _scheduleReexport();
      _notify();
    } finally {
      _starting = false;
    }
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
    _generation++;
    _repository = repository;
    await _changeSub?.cancel();
    _changeSub = repository.stream.listen((_) => _scheduleReexport());
    _scheduleReexport();
    await refreshAddresses();
    _notify();
  }

  /// 停止服务：取消变更监听、关端口、丢弃托管内容与库密码（生命周期：
  /// 手动关 / 应用退出；锁库不停服，解锁后经 [rebind] 自动恢复）。
  Future<void> stop() async {
    _generation++;
    _addressTimer?.cancel();
    _addressTimer = null;
    _reexportTimer?.cancel();
    _reexportTimer = null;
    await _changeSub?.cancel();
    _changeSub = null;
    _server.onPut = null;
    await _server.stop();
    await _mergeQueue;
    _repository = null;
    _libraryPassword = null;
    _lanAddress = null;
    _exportedFingerprint = null;
    _mergeQueue = Future<void>.value();
    _addresses = [];
    _addressChanged = false;
    _error = null;
    _server.onActivity = null;
    _notify();
  }

  /// 全量库数据指纹（确定性序列化哈希，用于变更判据）。
  static String _fingerprintOf(FullVaultData data) {
    return sha256
        .convert(
          utf8.encode(
            jsonEncode({
              'entries': [for (final e in data.entries) e.toJson()],
              'categories': [for (final c in data.categories) c.toJson()],
              'tags': [for (final t in data.tags) t.toJson()],
              'history': [for (final h in data.history) h.toJson()],
            }),
          ),
        )
        .toString();
  }

  bool _valid(int generation, VaultRepository repository) =>
      generation == _generation &&
      identical(repository, _repository) &&
      repository.isUnlocked &&
      isRunning;

  Future<WebDavPutOutcome> _onPut(Uint8List content) {
    final generation = _generation;
    final task = _mergeQueue.then((_) => _doMerge(content, generation));
    _mergeQueue = task.then((_) {}, onError: (Object _) {});
    return task;
  }

  WebDavPutOutcome _rejected(int code, String reason) {
    _error = reason;
    _notify();
    return WebDavPutOutcome.rejected(statusCode: code, reason: reason);
  }

  Future<WebDavPutOutcome> _doMerge(
    Uint8List content,
    int generation, {
    Map<String, bool> resolutions = const {},
    String? expectedRevision,
    String? uploadId,
  }) async {
    final repository = _repository;
    final password = _libraryPassword;
    if (repository == null ||
        password == null ||
        !_valid(generation, repository)) {
      return _rejected(423, '账号库已锁定或同步已停止，请解锁后重试保存');
    }
    try {
      final data = await _importService.parse(content, password);
      if (!_valid(generation, repository)) {
        return _rejected(423, '账号库已锁定，请解锁后重试保存');
      }
      final result = await _importService.mergeInto(
        data: data,
        repo: repository,
        deletionTimes: data.deletionTimes,
        synchronize: true,
        resolutions: resolutions,
        resolvedUploadId: uploadId,
        canCommit: () => _valid(generation, repository),
        beforeMerge: () {
          if (expectedRevision != null &&
              expectedRevision != _fingerprintOf(repository.allData())) {
            throw const _StaleResolution();
          }
        },
      );
      if (!_valid(generation, repository)) {
        return _rejected(423, '账号库已锁定，请解锁后重试保存');
      }
      _lastResult = result;
      _error = null;
      final snapshot = repository.allData();
      final fingerprint = _fingerprintOf(snapshot);
      // 内容与客户端一致时保留上传字节，客户端连续保存的哈希基线才稳定。
      if (_matchesIncoming(snapshot, data)) {
        _exportedFingerprint = fingerprint;
        _lastSuccess = DateTime.now();
        _notify();
        return const WebDavPutOutcome.acceptAsIs();
      }
      final merged = await _exportService.exportKdbx(
        data: snapshot,
        libraryPassword: password,
      );
      if (!_valid(generation, repository)) {
        return _rejected(423, '账号库已锁定，请解锁后重试保存');
      }
      _exportedFingerprint = fingerprint;
      _lastSuccess = DateTime.now();
      _notify();
      return WebDavPutOutcome.accepted(merged);
    } on KdbxSyncConflictException catch (_) {
      if (!_valid(generation, repository)) {
        return _rejected(423, '账号库已锁定，请解锁后重试保存');
      }
      try {
        await repository.savePendingLanSyncUpload(
          PendingLanSyncUpload(
            id: sha256.convert(content).toString(),
            content: base64Encode(content),
            createdAt: DateTime.now().millisecondsSinceEpoch,
          ),
          canCommit: () => _valid(generation, repository),
        );
      } on Object catch (_) {
        return _rejected(507, '冲突副本保存失败，请保留 KeePassium 本地改动并重试');
      }
      return _rejected(409, '同一秒内的修改存在冲突，请在 Vaultly 选择保留版本后重新加载');
    } on _StaleResolution catch (_) {
      return _rejected(409, '账号库已变化，请重新查看冲突再选择');
    } on KdbxImportException catch (_) {
      return _rejected(422, '库密码不匹配或文件损坏，未合并本次上传');
    } on Object catch (_) {
      return _rejected(
        repository.isUnlocked ? 500 : 423,
        repository.isUnlocked ? '同步未完成，请重试生成托管文件后重新加载' : '账号库已锁定，请解锁后重试保存',
      );
    }
  }

  /// 只比较可互通的字段、删除证据和历史；顺序和毫秒精度不参与。
  static bool _matchesIncoming(FullVaultData local, KdbxImportData incoming) {
    final remote = {for (final e in incoming.entries) e.entry.id: e};
    final active = local.entries.where((e) => e.deletedAt == null).toList();
    if (remote.length != active.length) return false;
    final categories = {for (final c in local.categories) c.id: c.name};
    final tags = {for (final t in local.tags) t.id: t.name};
    for (final entry in active) {
      final other = remote[entry.id];
      if (other == null ||
          entry.updatedAt ~/ 1000 != other.entry.updatedAt ~/ 1000 ||
          KdbxImportService.entryContent(
                entry,
                categories[entry.categoryId],
                entry.tagIds.map((id) => tags[id] ?? ''),
              ) !=
              KdbxImportService.entryContent(
                other.entry,
                other.categoryName,
                other.tagNames,
              )) {
        return false;
      }
      final history = {
        for (final h in other.history) '${h.changedAt ~/ 1000}:${h.password}',
      };
      if (local.history
          .where((h) => h.entryId == entry.id)
          .any(
            (h) => !history.contains('${h.changedAt ~/ 1000}:${h.password}'),
          )) {
        return false;
      }
    }
    for (final e in local.entries.where((e) => e.deletedAt != null)) {
      final deleted = incoming.deletionTimes[e.id];
      if (deleted == null || deleted ~/ 1000 < e.deletedAt! ~/ 1000) {
        return false;
      }
    }
    return true;
  }

  List<PendingLanSyncUpload> get pendingUploads =>
      _repository?.pendingLanSyncUploads ?? const [];

  Future<LanSyncConflictPreview> previewConflict(String id) async {
    final repo = _repository;
    final password = _libraryPassword;
    if (repo == null || !repo.isUnlocked || password == null) {
      throw StateError('账号库未解锁');
    }
    final generation = _generation;
    final pending = pendingUploads.firstWhere((p) => p.id == id);
    final data = await _importService.parse(
      base64Decode(pending.content),
      password,
    );
    if (!_valid(generation, repo)) throw StateError('账号库已锁定');
    final snapshot = repo.allData();
    return LanSyncConflictPreview(
      uploadId: id,
      revision: _fingerprintOf(snapshot),
      conflicts: KdbxImportService.conflictsFor(data, snapshot),
    );
  }

  Future<String?> resolveConflict(
    LanSyncConflictPreview preview,
    Map<String, bool> choices,
  ) async {
    final generation = _generation;
    final task = _mergeQueue.then((_) async {
      final pending = pendingUploads
          .where((p) => p.id == preview.uploadId)
          .firstOrNull;
      if (pending == null) return '待处理上传已不存在，请刷新';
      final outcome = await _doMerge(
        base64Decode(pending.content),
        generation,
        resolutions: choices,
        expectedRevision: preview.revision,
        uploadId: preview.uploadId,
      );
      if (!outcome.accepted) return outcome.reason;
      if (generation != _generation || !isRunning) return '同步会话已变化，请重试';
      _server.updateContent(
        outcome.newContent ?? base64Decode(pending.content),
      );
      _notify();
      return null;
    });
    _mergeQueue = task.then((_) {}, onError: (Object _) {});
    return task;
  }

  /// 重试已落库但尚未成功生成的托管文件。
  Future<void> retryExport() {
    final generation = _generation;
    final task = _mergeQueue.then((_) => _reexportHosted(generation));
    _mergeQueue = task.then((_) {}, onError: (Object _) {});
    return task;
  }

  /// 库变更 → 防抖重导出托管副本（changes/0023）。
  ///
  /// 防抖到期后把重导出排入 [_mergeQueue] 与 PUT 合并串行化，避免交错；
  /// 合并路径自身的广播亦走此处，但合并重导出已对齐数据指纹，
  /// 后续触发即为 no-op。
  void _scheduleReexport() {
    _reexportTimer?.cancel();
    final generation = _generation;
    _reexportTimer = Timer(reexportDebounce, () {
      final previous = _mergeQueue;
      final task = previous.then((_) => _reexportHosted(generation));
      // 队列吞掉异常避免悬空 Future 报错。
      _mergeQueue = task.then((_) {}, onError: (Object _) {});
    });
  }

  /// 以当前库状态重导出并替换托管内容；数据与已托管快照一致（如合并路径
  /// 自身的广播）或导出失败时静默跳过（不外泄任何敏感信息）。
  Future<void> _reexportHosted(int generation) async {
    final repository = _repository;
    final libraryPassword = _libraryPassword;
    if (repository == null ||
        libraryPassword == null ||
        !_valid(generation, repository)) {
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
      if (!_valid(generation, repository)) return;
      _server.updateContent(merged);
      _exportedFingerprint = fingerprint;
      _error = null;
      _notify();
    } on Object catch (_) {
      _error = '托管文件生成失败，请解锁后重试生成';
      _notify();
    }
  }

  /// 生成 32 位十六进制会话令牌（密码学随机）。
  String _generateToken() {
    final values = List<int>.generate(16, (_) => _random.nextInt(256));
    return values.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }
}

class _StaleResolution implements Exception {
  const _StaleResolution();
}
