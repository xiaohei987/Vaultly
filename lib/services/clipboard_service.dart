import 'dart:async';

import 'package:flutter/services.dart';

/// 剪贴板服务：复制敏感内容并在 N 秒后自动清空（features/0001）。
///
/// 清空前校验剪贴板内容仍是本次复制的内容，避免覆盖用户后续复制的数据。
class ClipboardService {
  ClipboardService({this.defaultSeconds = 60});

  int defaultSeconds;
  Timer? _timer;
  String? _pendingClear;

  Future<void> copy(String label, String value, {int? seconds}) async {
    await Clipboard.setData(ClipboardData(text: value));
    _pendingClear = value;
    _timer?.cancel();
    _timer = Timer(
      Duration(seconds: seconds ?? defaultSeconds),
      () => _clearIfUnchanged(),
    );
  }

  Future<void> _clearIfUnchanged() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    if (data?.text == _pendingClear) {
      await Clipboard.setData(const ClipboardData(text: ''));
    }
    _pendingClear = null;
  }

  /// 立即清空（锁定 / 退出页面时调用）。
  Future<void> clearNow() async {
    _timer?.cancel();
    _pendingClear = null;
    await Clipboard.setData(const ClipboardData(text: ''));
  }

  void dispose() {
    _timer?.cancel();
  }
}
