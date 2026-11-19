import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:vaultly/core/desktop_env.dart';
import 'package:vaultly/models/vault_models.dart';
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
        setupUrl: 'http://192.168.1.20:41000/setup?token=0123456789abcdef0123456789abcdef',
      ),
    );

    // 桌面无相机（features/0008）：扫码入口隐藏，凭据走手动文本路径；
    // 移动端保留二维码（features/0007）。
    if (DesktopEnv.isDesktop) {
      expect(find.byType(QrImageView), findsNothing);
      expect(find.textContaining('凭据即库写入入口'), findsOneWidget);
    } else {
      expect(find.byType(QrImageView), findsOneWidget);
      // 扫码配置引导模式提示（changes/0024 新语义，替代扫码直接下载）。
      expect(find.text('扫码打开配置引导页（下载 / 持续同步指引）'), findsOneWidget);
      expect(find.textContaining('二维码链接即库凭据入口'), findsOneWidget);
    }
    // 可复制文本行保留（扫码之外的兜底途径；桌面即主路径）。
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

  testWidgets('小屏大字体暗色显示同步错误与恢复入口，无溢出', (tester) async {
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          lanSyncControllerProvider.overrideWith(
            () => _Seeded(
              const LanSyncState(
                running: true,
                address: 'http://192.168.1.20:41000/vaultly.kdbx',
                username: 'vaultly',
                token: 'sample',
                progress: LanSyncProgress(
                  error: '账号库已锁定，请解锁后重试',
                  addressChanged: true,
                ),
              ),
            ),
          ),
        ],
        child: MaterialApp(
          theme: ThemeData.dark(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(2)),
            child: child!,
          ),
          home: const LanSyncPage(),
        ),
      ),
    );
    await tester.pump();
    await tester.scrollUntilVisible(find.text('数据同步状态'), 300);
    await tester.pump();
    expect(find.textContaining('服务开启不代表已同步'), findsOneWidget);
    expect(find.textContaining('账号库已锁定'), findsOneWidget);
    await tester.ensureVisible(find.text('重试生成托管文件'));
    await tester.pump();
    expect(find.text('刷新地址'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('冲突逐条选择，默认遮蔽敏感字段，完整选择后提交', (tester) async {
    final controller = _ConflictController();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [lanSyncControllerProvider.overrideWith(() => controller)],
        child: const MaterialApp(home: LanSyncPage()),
      ),
    );
    await tester.pump();
    await tester.scrollUntilVisible(find.text('处理冲突（1 次上传）'), 300);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('处理冲突（1 次上传）'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('处理冲突（1 次上传）'));
    await tester.pumpAndSettle();
    expect(find.text('选择冲突版本'), findsOneWidget);
    expect(find.textContaining('local-secret'), findsNothing);
    expect(find.textContaining('remote-secret'), findsNothing);
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '确认并合并上传'))
          .onPressed,
      isNull,
    );
    await tester.ensureVisible(find.text('采用 KeePassium'));
    await tester.tap(find.text('采用 KeePassium'));
    await tester.pump();
    await tester.tap(find.text('确认并合并上传'));
    await tester.pumpAndSettle();
    expect(controller.choices, {'entry': true});
    expect(find.textContaining('冲突已处理'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('修改库密码：两次输入不一致就地报错；确认后停服并提示重开（changes/0027）', (tester) async {
    final recorder = _Recording(
      const LanSyncState(
        running: true,
        address: 'http://192.168.1.20:41000/vaultly.kdbx',
        username: 'vaultly',
        token: 'fedcba9876543210fedcba9876543210',
        setupUrl: 'http://192.168.1.20:41000/setup?token=0123456789abcdef0123456789abcdef',
      ),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [lanSyncControllerProvider.overrideWith(() => recorder)],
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
      find.widgetWithText(TextField, '确认新库密码'),
      'other-pw',
    );
    await tester.tap(find.text('确认修改'));
    await tester.pump();
    expect(find.text('两次输入不一致'), findsOneWidget);
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(recorder.stopCalls, 0);

    // 修正一致后确认：弹窗关闭、停服、提示重新开启并输入新库密码。
    await tester.enterText(find.widgetWithText(TextField, '确认新库密码'), 'new-pw');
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

class _ConflictController extends LanSyncController {
  Map<String, bool>? choices;
  @override
  LanSyncState build() => const LanSyncState(
    running: true,
    address: 'http://192.168.1.20:41000/vaultly.kdbx',
    username: 'vaultly',
    token: 'sample',
    pendingUploadIds: ['upload'],
  );

  @override
  Future<LanSyncConflictPreview> previewConflict(String id) async =>
      const LanSyncConflictPreview(
        uploadId: 'upload',
        revision: 'version',
        conflicts: [
          LanSyncConflict(
            id: 'entry',
            local: AccountEntry(
              id: 'entry',
              categoryId: 'category',
              name: '账号',
              password: 'local-secret',
              createdAt: 1,
              updatedAt: 1,
            ),
            incoming: AccountEntry(
              id: 'entry',
              categoryId: 'category',
              name: '账号',
              password: 'remote-secret',
              createdAt: 1,
              updatedAt: 1,
            ),
          ),
        ],
      );

  @override
  Future<String?> resolveConflict(
    LanSyncConflictPreview preview,
    Map<String, bool> choices,
  ) async {
    this.choices = choices;
    return null;
  }
}
