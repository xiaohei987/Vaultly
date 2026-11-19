import 'vault_models.dart';

/// 未合并的上传：仅随账号库整体加密保存，不进入备份或诊断日志。
class PendingLanSyncUpload {
  const PendingLanSyncUpload({
    required this.id,
    required this.content,
    required this.createdAt,
  });

  final String id;
  final String content;
  final int createdAt;

  Map<String, Object?> toJson() => {
    'id': id,
    'content': content,
    'createdAt': createdAt,
  };

  factory PendingLanSyncUpload.fromJson(Map<String, Object?> json) =>
      PendingLanSyncUpload(
        id: json['id']! as String,
        content: json['content']! as String,
        createdAt: json['createdAt']! as int,
      );
}

/// 同秒内无法安全按时间决定的条目版本；敏感内容由界面默认遮蔽。
class LanSyncConflict {
  const LanSyncConflict({
    required this.id,
    required this.local,
    this.incoming,
    this.deletionTime,
    this.localCategory,
    this.incomingCategory,
    this.localTags = const [],
    this.incomingTags = const [],
  });

  final String id;
  final AccountEntry local;
  final AccountEntry? incoming;
  final int? deletionTime;
  final String? localCategory;
  final String? incomingCategory;
  final List<String> localTags;
  final List<String> incomingTags;
}

/// 冲突预览绑定库版本，避免用户选择后覆盖期间发生的新修改。
class LanSyncConflictPreview {
  const LanSyncConflictPreview({
    required this.uploadId,
    required this.revision,
    required this.conflicts,
  });

  final String uploadId;
  final String revision;
  final List<LanSyncConflict> conflicts;
}

/// 同步进度不包含任何条目内容或凭据，可在状态卡安全展示。
class LanSyncProgress {
  const LanSyncProgress({
    this.lastRequest,
    this.lastSuccess,
    this.added = 0,
    this.updated = 0,
    this.deleted = 0,
    this.pending = 0,
    this.error,
    this.addressChanged = false,
  });

  final DateTime? lastRequest;
  final DateTime? lastSuccess;
  final int added;
  final int updated;
  final int deleted;
  final int pending;
  final String? error;
  final bool addressChanged;
}
