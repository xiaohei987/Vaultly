import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// 主密码确认弹层（敏感操作确认惯例，features/0002 导出与
/// features/0005 二维码导出 / 导入共用）。
///
/// 提交回调在 busy 态执行（校验 / KDF 派生等耗时操作期间按钮禁用、
/// 呈进度指示）；回调返回 null 视为成功，弹层以输入的密码关闭；
/// 返回文案作为错误内联展示，弹层保持打开以便重试。
class PasswordPromptDialog extends StatefulWidget {
  const PasswordPromptDialog({
    super.key,
    required this.title,
    required this.submitLabel,
    required this.onSubmit,
    this.hint,
  });

  final String title;
  final String submitLabel;

  /// 弹层顶部的辅助说明。
  final String? hint;

  /// 执行敏感操作（主密码校验 / 派生 / 解密等）。返回 null 表示成功；
  /// 返回文案作为错误信息展示。
  final Future<String?> Function(String password) onSubmit;

  /// 弹出并返回输入的主密码；取消或失败后直接关闭返回 null。
  static Future<String?> show(
    BuildContext context, {
    required String title,
    required String submitLabel,
    required Future<String?> Function(String password) onSubmit,
    String? hint,
  }) {
    return showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (_) => PasswordPromptDialog(
        title: title,
        submitLabel: submitLabel,
        onSubmit: onSubmit,
        hint: hint,
      ),
    );
  }

  @override
  State<PasswordPromptDialog> createState() => _PasswordPromptDialogState();
}

class _PasswordPromptDialogState extends State<PasswordPromptDialog> {
  final _controller = TextEditingController();
  bool _obscure = true;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy || _controller.text.isEmpty) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final error = await widget.onSubmit(_controller.text);
      if (!mounted) {
        return;
      }
      if (error == null) {
        Navigator.of(context).pop(_controller.text);
        return;
      }
      setState(() => _error = error);
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (widget.hint != null) ...[
            Text(widget.hint!),
            const SizedBox(height: 16),
          ],
          TextField(
            controller: _controller,
            autofocus: true,
            obscureText: _obscure,
            enableSuggestions: false,
            autocorrect: false,
            enabled: !_busy,
            inputFormatters: [FilteringTextInputFormatter.singleLineFormatter],
            onSubmitted: (_) => _submit(),
            decoration: InputDecoration(
              labelText: '主密码',
              suffixIcon: IconButton(
                icon: Icon(_obscure ? Icons.visibility_off : Icons.visibility),
                onPressed: () => setState(() => _obscure = !_obscure),
              ),
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(
              _error!,
              style: TextStyle(
                color: Theme.of(context).colorScheme.error,
                fontSize: 13,
              ),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _busy ? null : _submit,
          child: _busy
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Text(widget.submitLabel),
        ),
      ],
    );
  }
}
