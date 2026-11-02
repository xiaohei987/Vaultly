import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../services/qr_export_service.dart';
import '../../state/providers.dart';

/// 全屏二维码展示页（features/0005 导出侧）。
///
/// 居中大码 + 120 秒倒计时环 + 警示文案；每轮换周期整码重新生成
/// （新时间戳 T + 新 nonce + 重派生 WK，见 ADR 0010）。离开展示页 /
/// 应用切后台后恢复 / 应用锁定即销毁会话派生值并退出，再次进入需
/// 重新输入主密码。
class QrExportPage extends ConsumerStatefulWidget {
  const QrExportPage({super.key, required this.session});

  final QrExportSession session;

  @override
  ConsumerState<QrExportPage> createState() => _QrExportPageState();
}

class _QrExportPageState extends ConsumerState<QrExportPage>
    with WidgetsBindingObserver {
  String? _uri;
  int _secondsLeft = 0;
  Timer? _ticker;
  bool _regenerating = false;
  bool _wasPaused = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _regenerate();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
  }

  @override
  void dispose() {
    _ticker?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    // 离页（含被锁定流程 popUntil 清栈）即销毁缓存的派生中间值。
    widget.session.destroy();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 切后台（paused）之后恢复即销毁会话并退出展示；
    // 后台期间无法执行 UI 操作，恢复瞬间完成销毁与退出。
    if (state == AppLifecycleState.paused) {
      _wasPaused = true;
    } else if (state == AppLifecycleState.resumed && _wasPaused) {
      _wasPaused = false;
      _destroyAndClose();
    }
  }

  void _tick() {
    if (_regenerating) {
      return;
    }
    if (_uri == null) {
      // 首码尚未生成（provider 未就绪或派生中）：下一秒重试。
      _regenerate();
      return;
    }
    setState(() => _secondsLeft -= 1);
    if (_secondsLeft <= 0) {
      _regenerate();
    }
  }

  /// 整码重新生成：读取当前全部活动条目（不含回收站）构建新载荷。
  Future<void> _regenerate() async {
    if (_regenerating) {
      return;
    }
    _regenerating = true;
    try {
      final repo = ref.read(vaultSessionProvider).value?.repository;
      if (repo == null || !repo.isUnlocked) {
        // 会话 / 仓库尚未就绪（provider 加载中）：等下一秒 ticker 重试；
        // 锁定流程由 LockGate 清栈销毁本页，无需在此处理。
        return;
      }
      final entries = repo.filteredEntries(const EntryFilter());
      final uri = await widget.session.buildUri(entries);
      if (!mounted) {
        return;
      }
      setState(() {
        _uri = uri;
        _secondsLeft = widget.session.validSeconds;
      });
    } on QrExportCapacityException {
      // 展示期间条目超出单码容量（异常路径，入口处已预检）：阻断并退出。
      if (mounted) {
        final messenger = ScaffoldMessenger.of(context);
        messenger.showSnackBar(
          const SnackBar(content: Text('账号数据超出单码容量，请使用备份文件导出')),
        );
        Navigator.of(context).pop();
      }
    } on Object {
      // 库被锁定等状态变化：按会话失效处理。
      if (mounted) {
        _destroyAndClose();
      }
    } finally {
      _regenerating = false;
    }
  }

  void _destroyAndClose() {
    widget.session.destroy();
    if (mounted && Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('二维码导出'),
        automaticallyImplyLeading: false,
        leading: IconButton(
          icon: const Icon(Icons.close),
          tooltip: '关闭',
          onPressed: () => Navigator.of(context).pop(),
        ),
      ),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // 二维码须浅底深点才可被相机识别，底色固定白色（深浅主题一致）。
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: _uri == null
                      ? const SizedBox(
                          width: 280,
                          height: 280,
                          child: Center(child: CircularProgressIndicator()),
                        )
                      : QrImageView(
                          data: _uri!,
                          version: QrVersions.auto,
                          errorCorrectionLevel: QrErrorCorrectLevel.L,
                          size: 280,
                          backgroundColor: Colors.white,
                          padding: EdgeInsets.zero,
                        ),
                ),
                const SizedBox(height: 20),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      width: 28,
                      height: 28,
                      child: CircularProgressIndicator(
                        value: _uri == null
                            ? null
                            : _secondsLeft / widget.session.validSeconds,
                        strokeWidth: 3,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Text(
                      _uri == null ? '正在生成…' : '$_secondsLeft 秒后自动刷新',
                      style: theme.textTheme.bodyMedium,
                    ),
                  ],
                ),
                const SizedBox(height: 24),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(
                              Icons.warning_amber_rounded,
                              size: 20,
                              color: theme.colorScheme.error,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                '二维码包含全部账号数据（已加密），请勿截图外传；'
                                '2 分钟后自动失效',
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  color: theme.colorScheme.error,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        Text(
                          '在另一台设备打开 Vaultly，使用底部「扫码」识别本码，'
                          '输入本机主密码后即可导入全部账号。',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                            height: 1.5,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
