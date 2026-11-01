import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../state/providers.dart';

/// 复制并按设置自动清空剪贴板（features/0001：复制后 N 秒清空）。
Future<void> copyWithAutoClear(
  BuildContext context,
  String value, {
  required String label,
  int? seconds,
}) async {
  if (value.isEmpty) {
    return;
  }
  final container = ProviderScope.containerOf(context);
  final service = container.read(clipboardServiceProvider);
  await service.copy(label, value, seconds: seconds);
  if (context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('$label 已复制，剪贴板将自动清空'),
        duration: const Duration(seconds: 2),
      ),
    );
  }
}
