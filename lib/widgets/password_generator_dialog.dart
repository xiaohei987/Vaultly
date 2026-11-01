import 'package:flutter/material.dart';

import '../services/password_generator.dart';

/// 随机密码生成对话框（features/0001：长度 / 字符集可调）。
///
/// 返回生成的密码；取消返回 null。
class PasswordGeneratorDialog extends StatefulWidget {
  const PasswordGeneratorDialog({super.key, this.initialLength = 16});

  final int initialLength;

  @override
  State<PasswordGeneratorDialog> createState() =>
      _PasswordGeneratorDialogState();
}

class _PasswordGeneratorDialogState extends State<PasswordGeneratorDialog> {
  final _generator = PasswordGenerator();

  late int _length = widget.initialLength.clamp(8, 64);
  bool _lower = true;
  bool _upper = true;
  bool _digits = true;
  bool _symbols = true;
  String _preview = '';

  @override
  void initState() {
    super.initState();
    _regenerate();
  }

  void _regenerate() {
    setState(() {
      try {
        _preview = _generator.generate(
          length: _length,
          lower: _lower,
          upper: _upper,
          digits: _digits,
          symbols: _symbols,
        );
      } on ArgumentError {
        _preview = '';
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('生成随机强密码'),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: SelectableText(
                      _preview.isEmpty ? '至少选择一个字符集' : _preview,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: '重新生成',
                    icon: const Icon(Icons.refresh),
                    onPressed: _regenerate,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                const Text('长度'),
                Expanded(
                  child: Slider(
                    value: _length.toDouble(),
                    min: 8,
                    max: 64,
                    divisions: 56,
                    label: '$_length',
                    onChanged: (v) {
                      _length = v.round();
                      _regenerate();
                    },
                  ),
                ),
                SizedBox(
                  width: 32,
                  child: Text('$_length', textAlign: TextAlign.end),
                ),
              ],
            ),
            CheckboxListTile(
              dense: true,
              title: const Text('小写字母（a-z）'),
              value: _lower,
              onChanged: (v) {
                _lower = v ?? false;
                _regenerate();
              },
              contentPadding: EdgeInsets.zero,
            ),
            CheckboxListTile(
              dense: true,
              title: const Text('大写字母（A-Z）'),
              value: _upper,
              onChanged: (v) {
                _upper = v ?? false;
                _regenerate();
              },
              contentPadding: EdgeInsets.zero,
            ),
            CheckboxListTile(
              dense: true,
              title: const Text('数字（0-9）'),
              value: _digits,
              onChanged: (v) {
                _digits = v ?? false;
                _regenerate();
              },
              contentPadding: EdgeInsets.zero,
            ),
            CheckboxListTile(
              dense: true,
              title: const Text('符号'),
              value: _symbols,
              onChanged: (v) {
                _symbols = v ?? false;
                _regenerate();
              },
              contentPadding: EdgeInsets.zero,
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _preview.isEmpty ? null : () => Navigator.pop(context, _preview),
          child: const Text('使用此密码'),
        ),
      ],
    );
  }
}
