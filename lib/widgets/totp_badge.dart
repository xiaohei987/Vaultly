import 'dart:async';

import 'package:flutter/material.dart';

import '../core/base32.dart';
import '../services/totp.dart';
import 'copy_helpers.dart';

/// TOTP 动态验证码展示：实时刷新 + 周期进度条 + 复制。
class TotpBadge extends StatefulWidget {
  const TotpBadge({
    super.key,
    required this.secretBase32,
    required this.algorithm,
    required this.digits,
    required this.period,
  });

  final String secretBase32;
  final TotpAlgorithm algorithm;
  final int digits;
  final int period;

  @override
  State<TotpBadge> createState() => _TotpBadgeState();
}

class _TotpBadgeState extends State<TotpBadge> {
  Timer? _timer;
  String _code = '';
  double _progress = 1;

  @override
  void initState() {
    super.initState();
    _tick();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _tick() {
    try {
      final code = TotpService.generateCode(
        secretBase32: widget.secretBase32,
        digits: widget.digits,
        period: widget.period,
        algorithm: widget.algorithm,
      );
      setState(() {
        _code = code;
        _progress =
            TotpService.remainingMs(period: widget.period) / (widget.period * 1000);
      });
    } on FormatException {
      _timer?.cancel();
      if (mounted) {
        setState(() => _code = '密钥无效');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!Base32.looksLikeBase32(widget.secretBase32)) {
      return const SizedBox.shrink();
    }
    final theme = Theme.of(context);
    // 剩余不足 5 秒转警示红（颜色之外仍有进度条长度作冗余指示）。
    final urgent = _progress * widget.period * 1000 <= 5000;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text(
              _code.isEmpty ? '……' : _code,
              style: theme.textTheme.headlineMedium?.copyWith(
                fontFeatures: const [FontFeature.tabularFigures()],
                fontWeight: FontWeight.w600,
                letterSpacing: 4,
              ),
            ),
            const SizedBox(width: 12),
            IconButton(
              tooltip: '复制验证码',
              icon: const Icon(Icons.copy_all_rounded, size: 20),
              onPressed: () => copyWithAutoClear(context, _code, label: '验证码'),
            ),
          ],
        ),
        const SizedBox(height: 8),
        LinearProgressIndicator(
          value: _progress,
          minHeight: 6,
          borderRadius: BorderRadius.circular(999),
          color: urgent ? theme.colorScheme.error : theme.colorScheme.primary,
        ),
      ],
    );
  }
}
