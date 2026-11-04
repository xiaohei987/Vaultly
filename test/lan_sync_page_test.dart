import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:vaultly/pages/keepass/lan_sync_page.dart';
import 'package:vaultly/state/providers.dart';

/// 局域网同步页验收（changes/0018 / 0024）：
/// - 服务运行时展示扫码二维码区域（qr_flutter 不公开编码字符串，链接内容
///   契约由 `lan_sync_service_test` 的 setupUrl / downloadUrl 用例承载：
///   免凭据、无 userinfo 形式、引导页与下载端点同一令牌）；
/// - 二维码语义为配置引导页链接（changes/0024：一次扫码覆盖下载导入与
///   持续同步配置两条路径）；
/// - 地址 / 用户名 / 令牌可复制文本行保留（扫码之外的兜底途径）；
/// - 服务未运行时不展示凭据卡片与二维码。
void main() {
  Future<void> pumpPage(
    WidgetTester tester, {
    LanSyncState state = const LanSyncState(),
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          lanSyncControllerProvider.overrideWith(() => _Seeded(state)),
        ],
        child: const MaterialApp(home: LanSyncPage()),
      ),
    );
    await tester.pump();
  }

  testWidgets('运行中：展示扫码配置引导二维码与可复制文本行，不展示库密码', (tester) async {
    await pumpPage(
      tester,
      state: const LanSyncState(
        running: true,
        address: 'http://192.168.1.20:41000/vaultly.kdbx',
        username: 'vaultly',
        token: 'fedcba9876543210fedcba9876543210',
        setupUrl:
            'http://192.168.1.20:41000/setup?token=0123456789abcdef0123456789abcdef',
      ),
    );

    expect(find.byType(QrImageView), findsOneWidget);
    // 扫码配置引导模式提示（changes/0024 新语义，替代扫码直接下载）。
    expect(find.text('扫码打开配置引导页（下载 / 持续同步指引）'), findsOneWidget);
    expect(find.textContaining('二维码链接即库凭据入口'), findsOneWidget);
    // 可复制文本行保留（扫码之外的兜底途径）。
    expect(find.text('服务地址'), findsOneWidget);
    expect(find.text('用户名'), findsOneWidget);
    expect(find.text('令牌'), findsOneWidget);
    expect(find.textContaining('vaultly.kdbx'), findsOneWidget);
    // 库密码不在页面展示（changes/0022 撤销 0021 的展示行，
    // 仅在开启服务时的输入框中可见）。
    expect(find.textContaining('库密码（打开库文件用）'), findsNothing);
    expect(find.byIcon(Icons.visibility_outlined), findsNothing);
  });

  testWidgets('未运行：不展示凭据卡片与二维码', (tester) async {
    await pumpPage(tester);

    expect(find.byType(QrImageView), findsNothing);
    expect(find.text('服务地址'), findsNothing);
    expect(find.text('用户名'), findsNothing);
    expect(find.text('令牌'), findsNothing);
    expect(find.text('修改库密码'), findsNothing);
  });

  testWidgets('修改库密码：两次输入不一致就地报错；确认后停服并提示重开（changes/0027）',
      (tester) async {
    final recorder = _Recording(
      const LanSyncState(
        running: true,
        address: 'http://192.168.1.20:41000/vaultly.kdbx',
        username: 'vaultly',
        token: 'fedcba9876543210fedcba9876543210',
        setupUrl:
            'http://192.168.1.20:41000/setup?token=0123456789abcdef0123456789abcdef',
      ),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          lanSyncControllerProvider.overrideWith(() => recorder),
        ],
        child: const MaterialApp(home: LanSyncPage()),
      ),
    );
    await tester.pump();

    // 运行中展示修改入口；列表较长，先滚动到可见再点击弹出弹窗。
    await tester.ensureVisible(find.text('修改库密码'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('修改库密码'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);

    // 两次输入不一致：确认行就地报错，弹窗不关闭、服务不停。
    await tester.enterText(find.widgetWithText(TextField, '新库密码'), 'new-pw');
    await tester.enterText(
        find.widgetWithText(TextField, '确认新库密码'), 'other-pw');
    await tester.tap(find.text('确认修改'));
    await tester.pump();
    expect(find.text('两次输入不一致'), findsOneWidget);
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(recorder.stopCalls, 0);

    // 修正一致后确认：弹窗关闭、停服、提示重新开启并输入新库密码。
    await tester.enterText(
        find.widgetWithText(TextField, '确认新库密码'), 'new-pw');
    await tester.tap(find.text('确认修改'));
    await tester.pumpAndSettle();
    expect(recorder.stopCalls, 1);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.textContaining('库密码已更改'), findsOneWidget);
  });
}

/// 固定运行态的种子控制器（页面只读展示，不触发开关行为）。
class _Seeded extends LanSyncController {
  _Seeded(this.seed);

  final LanSyncState seed;

  @override
  LanSyncState build() => seed;
}

/// 记录 stop 调用的种子控制器（修改库密码流程验收）。
class _Recording extends LanSyncController {
  _Recording(this.seed);

  final LanSyncState seed;
  int stopCalls = 0;

  @override
  LanSyncState build() => seed;

  @override
  Future<void> stop({bool rotateTokens = false}) async {
    stopCalls++;
  }
}
