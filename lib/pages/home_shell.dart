import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'entries_page.dart';
import 'entry/entry_edit_page.dart';
import 'settings/settings_page.dart';
import '../widgets/totp_scan.dart';

/// 主界面：条目列表 + 设置，底部导航；中间「扫码」为动作入口
/// （features/0004）：唤起扫描页，识别成功进入预填密钥的新增条目页。
class HomeShell extends ConsumerStatefulWidget {
  const HomeShell({super.key});

  @override
  ConsumerState<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends ConsumerState<HomeShell> {
  int _index = 0;
  bool _scanning = false;

  /// 底部「扫码」：识别成功后分流（features/0005）——全账号导出码就地
  /// 进入导入流程；其余文本进入新增条目页预填 TOTP。取消 / 失败停留在
  /// 当前页。进行中忽略重复触发。
  Future<void> _scanToNewEntry() async {
    if (_scanning) {
      return;
    }
    _scanning = true;
    try {
      final text = await scanQrText(context, ref);
      if (text == null || !mounted) {
        return;
      }
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => EntryEditPage(initialTotp: text),
        ),
      );
    } finally {
      _scanning = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: _index == 0 ? const EntriesPage() : const SettingsPage(),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _index,
        onDestinationSelected: (i) {
          if (i == 1) {
            // 中间「扫码」是动作入口，不切换页签
            _scanToNewEntry();
            return;
          }
          setState(() => _index = i);
        },
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.key_outlined),
            selectedIcon: Icon(Icons.key),
            label: '账号',
          ),
          NavigationDestination(
            icon: Icon(Icons.qr_code_scanner),
            label: '扫码',
          ),
          NavigationDestination(
            icon: Icon(Icons.settings_outlined),
            selectedIcon: Icon(Icons.settings),
            label: '设置',
          ),
        ],
      ),
    );
  }
}
