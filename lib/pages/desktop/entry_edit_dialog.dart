import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../state/providers.dart';
import '../entry/entry_edit_page.dart';

/// 新增 / 编辑条目居中模态对话框（features/0009）：承载
/// [EntryEditForm] 表单内核（与移动端整页共用），约 680px 宽、
/// 窗口过小时自适应收窄。Esc / 取消在有未保存修改时二次确认；
/// 保存走既有 `repo.upsertEntry`，新增成功后详情面板选中该条目。
class EntryEditDialog extends ConsumerStatefulWidget {
  const EntryEditDialog._({this.entryId});

  final String? entryId;

  /// 打开对话框（新增：不传 entryId；编辑：传条目 id）。
  ///
  /// barrier 可点击：外部点击与 Esc 同样走 PopScope 二次确认
  /// （barrierDismissible=false 会连 Esc 弹出判定一并禁用）。
  static Future<void> show(BuildContext context, {String? entryId}) {
    return showDialog<void>(
      context: context,
      barrierDismissible: true,
      builder: (_) => EntryEditDialog._(entryId: entryId),
    );
  }

  @override
  ConsumerState<EntryEditDialog> createState() => _EntryEditDialogState();
}

class _EntryEditDialogState extends ConsumerState<EntryEditDialog> {
  final _controller = EntryEditFormController();

  Future<bool> _confirmDiscard() async {
    final result = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('放弃未保存的修改？'),
        content: const Text('表单内容尚未保存，关闭后将丢失本次修改。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('继续编辑'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('放弃修改'),
          ),
        ],
      ),
    );
    return result == true;
  }

  /// 关闭请求（Esc / 关闭 / 取消共用）：有未保存修改时先二次确认。
  Future<void> _requestClose() async {
    if (_controller.isDirty && !await _confirmDiscard()) {
      return;
    }
    if (!mounted) {
      return;
    }
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;
    final dialogWidth = size.width.clamp(0, 680).toDouble();
    final dialogHeight = (size.height * 0.88).clamp(0.0, 720.0).toDouble();
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) {
          return;
        }
        await _requestClose();
      },
      child: Dialog(
        child: Focus(
          // 对话框内容自身持有焦点：Esc 的弹出判定经本节点冒泡到路由，
          // 不依赖内部可聚焦控件的存在。
          autofocus: true,
          skipTraversal: true,
          child: SizedBox(
            width: dialogWidth,
            height: dialogHeight,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 16, 8, 0),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          widget.entryId == null ? '新增账号' : '编辑账号',
                          style: Theme.of(context).textTheme.titleLarge,
                        ),
                      ),
                      IconButton(
                        tooltip: '关闭',
                        icon: const Icon(Icons.close),
                        onPressed: _requestClose,
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                Expanded(
                  child: EntryEditForm(
                    controller: _controller,
                    entryId: widget.entryId,
                    onSaved: (entryId) {
                      // 新增成功后详情面板选中该条目（对话框关闭前 ref 可用）。
                      ref
                          .read(selectedEntryIdProvider.notifier)
                          .select(entryId);
                    },
                  ),
                ),
                const Divider(height: 1),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      OutlinedButton(
                        onPressed: _requestClose,
                        child: const Text('取消'),
                      ),
                      const SizedBox(width: 12),
                      FilledButton.icon(
                        // 表单装载前 save 为 no-op；按下时控制器已就绪，
                        // 不以构建期的 ready 态禁用（避免装载后仍不可点）。
                        onPressed: () => _controller.save(),
                        icon: const Icon(Icons.check, size: 20),
                        label: const Text('保存'),
                      ),
                    ],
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
