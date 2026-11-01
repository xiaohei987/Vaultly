import 'dart:convert';
import 'dart:io';

/// 应用设置（非敏感项，JSON 持久化于应用数据目录）。
///
/// 敏感项（RK 等）不在此存储，走平台安全存储（platform_channels）。
class SettingsService {
  SettingsService({required this.file});

  final File file;

  /// 剪贴板自动清空秒数（features/0001 待定项决策：默认 60s）。
  int clipboardClearSeconds = 60;

  /// 自动锁定分钟数（features/0001 待定项决策：默认 5 分钟）。
  int autoLockMinutes = 5;

  /// 生物识别开关（提示用；权威状态在 vault meta 包装记录）。
  bool biometricEnabled = false;

  /// 上次成功导出备份时间（30 天备份提醒，ADR 0006 / features/0002）。
  int? lastBackupAt;

  /// 主题模式（0 跟随系统 / 1 浅色 / 2 深色）。非敏感项。
  int themeMode = 0;

  Future<void> load() async {
    if (!file.existsSync()) {
      return;
    }
    try {
      final json = jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
      clipboardClearSeconds = (json['clipboardClearSeconds'] ?? 60) as int;
      autoLockMinutes = (json['autoLockMinutes'] ?? 5) as int;
      biometricEnabled = (json['biometricEnabled'] ?? false) as bool;
      lastBackupAt = json['lastBackupAt'] as int?;
      themeMode = (json['themeMode'] ?? 0) as int;
    } on Object {
      // 设置文件损坏时回到默认值。
      clipboardClearSeconds = 60;
      autoLockMinutes = 5;
      biometricEnabled = false;
      lastBackupAt = null;
      themeMode = 0;
    }
  }

  Future<void> save() async {
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(
      jsonEncode({
        'clipboardClearSeconds': clipboardClearSeconds,
        'autoLockMinutes': autoLockMinutes,
        'biometricEnabled': biometricEnabled,
        'lastBackupAt': lastBackupAt,
        'themeMode': themeMode,
      }),
      flush: true,
    );
    await tmp.rename(file.path);
  }

  /// 距上次备份是否超过 [days] 天（用于设置页提醒）。
  bool needsBackupReminder({int days = 30}) {
    if (lastBackupAt == null) {
      return true;
    }
    final elapsed = DateTime.now().millisecondsSinceEpoch - lastBackupAt!;
    return elapsed > days * 24 * 3600 * 1000;
  }
}
