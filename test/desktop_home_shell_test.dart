import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vaultly/models/vault_models.dart';
import 'package:vaultly/pages/desktop/desktop_nav_tile.dart';
import 'package:vaultly/pages/desktop_home_shell.dart';
import 'package:vaultly/services/crypto/kdf.dart';
import 'package:vaultly/services/crypto/key_wrapper.dart';
import 'package:vaultly/services/platform/platform_channels.dart';
import 'package:vaultly/services/settings_service.dart';
import 'package:vaultly/state/providers.dart';
import 'package:vaultly/theme/app_theme.dart';

/// 桌面壳验收（features/0009）：
/// - 桌面分支无手机组件残留（底部导航 / FAB / 过滤条）；
/// - 侧栏各导航项过滤正确（全部 / 收藏 / 回收站 / 分类 / 标签）、激活态
///   高亮、展开 / 折叠切换；
/// - 顶部搜索即时过滤、详情面板选中联动、删除后回落空态；
/// - 应用内快捷键 Ctrl+F / Ctrl+N / Ctrl+L / ↑↓ / Enter / Esc；
/// - 900×600 最小窗口与明暗主题下布局可用、无溢出异常。
void main() {
  late Directory tmp;
  late FakePlatformGateway platform;
  late SettingsService settings;
  late VaultSession session;
  late ProviderContainer container;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('vaultly_desktop_shell_test');
    platform = FakePlatformGateway(appDir: tmp.path);
    settings = SettingsService(
      file: File('${tmp.path}${Platform.pathSeparator}settings.json'),
    );
    await settings.load();
    session = VaultSession(
      appDir: tmp.path,
      platform: platform,
      settings: settings,
      keyWrapper: KeyWrapper(
        // 测试用小参数（生产 m=64MiB/t=3/p=1）。
        kdf: const KdfService(memoryKiB: 1024, iterations: 1, parallelism: 1),
      ),
    );
    await session.createVault('master-pw-1');
    final repo = session.repository!;
    final tag = await repo.createTag('工作');
    // 预置分类为 UUID id，条目分类取前两个内置分类。
    final categories = repo.snapshot.categories;
    await repo.addEntries([
      AccountEntry(
        id: 'e1',
        categoryId: categories.first.id,
        name: 'GitHub',
        account: 'user@example.com',
        password: 'Str0ng-Pass!',
        totpSecret: 'JBSWY3DPEHPK3PXP',
        favorite: true,
        createdAt: 1000,
        updatedAt: 1000,
      ),
      AccountEntry(
        id: 'e2',
        categoryId: categories[1].id,
        name: 'WeChat',
        account: 'wx_001',
        password: 'weak',
        createdAt: 2000,
        updatedAt: 2000,
      ),
    ]);
    // e1 挂标签（addEntries 后单独更新）。
    final e1 = repo.entryById('e1')!;
    await repo.upsertEntry(e1.copyWith(tagIds: [tag.id]), previous: e1);
    // e3 进回收站。
    await repo.addEntries([
      AccountEntry(
        id: 'e3',
        categoryId: categories.first.id,
        name: 'OldSite',
        account: 'old@example.com',
        password: 'P@ss-Old',
        createdAt: 500,
        updatedAt: 500,
      ),
    ]);
    await repo.delete('e3');

    container = ProviderContainer(
      overrides: [
        platformGatewayProvider.overrideWithValue(platform),
        vaultSessionProvider.overrideWith((ref) async => session),
        sessionProvider.overrideWith(_StubSessionController.new),
      ],
    );
    addTearDown(container.dispose);
  });

  tearDown(() async {
    // Windows 下写盘 isolate 可能短暂占用文件，失败重试删除。
    for (var i = 0; i < 10; i++) {
      try {
        tmp.deleteSync(recursive: true);
        return;
      } on FileSystemException {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
  });

  Future<void> pumpShell(
    WidgetTester tester, {
    Size size = const Size(1280, 720),
    bool dark = false,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: dark ? VaultlyTheme.dark() : VaultlyTheme.light(),
          home: const DesktopHomeShell(),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// 触发真实库文件写盘（isolate 加密）的交互：在 FakeAsync 测试区内
  /// 以 runAsync 让真实异步完成（轮询 [until] 条件成立），再回
  /// pumpAndSettle 刷新列表。
  Future<void> tapInRealAsync(
    WidgetTester tester,
    Finder finder, {
    bool Function()? until,
  }) async {
    await tester.runAsync(() async {
      await tester.tap(finder);
      final deadline = DateTime.now().add(const Duration(seconds: 10));
      while (until != null &&
          !until() &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pumpAndSettle();
  }

  Future<void> sendChord(WidgetTester tester, LogicalKeyboardKey key) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(key);
    await tester.sendKeyUpEvent(key);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
  }

  testWidgets('桌面分支无手机组件残留：无底部导航 / FAB / FilterChip 过滤条',
      (tester) async {
    await pumpShell(tester);
    expect(find.byType(NavigationBar), findsNothing);
    expect(find.byType(FloatingActionButton), findsNothing);
    expect(find.byType(FilterChip), findsNothing);
    // 侧栏品牌与分区可达。
    expect(find.text('Vaultly'), findsOneWidget);
    expect(find.text('全部账号'), findsOneWidget);
    expect(find.text('收藏'), findsOneWidget);
    expect(find.text('回收站'), findsOneWidget);
    expect(find.text('局域网同步'), findsOneWidget);
    expect(find.text('设置'), findsOneWidget);
    expect(find.text('立即锁定'), findsOneWidget);
  });

  testWidgets('侧栏过滤：收藏 / 回收站（含恢复）/ 分类，激活态高亮', (tester) async {
    await pumpShell(tester);
    // 默认全部：两个未删除条目都可见，回收站条目不可见。
    expect(find.text('GitHub'), findsOneWidget);
    expect(find.text('WeChat'), findsOneWidget);
    expect(find.text('OldSite'), findsNothing);

    await tester.tap(find.text('收藏'));
    await tester.pumpAndSettle();
    expect(find.text('GitHub'), findsOneWidget);
    expect(find.text('WeChat'), findsNothing);

    await tester.tap(find.text('回收站'));
    await tester.pumpAndSettle();
    expect(find.text('OldSite'), findsOneWidget);
    // 回收站视图行尾提供恢复 / 彻底删除动作。
    expect(find.byIcon(Icons.restore), findsOneWidget);
    expect(find.byIcon(Icons.delete_forever), findsOneWidget);
    // 恢复后从回收站列表消失（恢复写盘走真实异步）。
    await tapInRealAsync(
      tester,
      find.byIcon(Icons.restore),
      until: () => session.repository!
          .filteredEntries(const EntryFilter(trash: true))
          .isEmpty,
    );
    expect(find.text('OldSite'), findsNothing);

    // 分类过滤（用库内第一个内置分类）。
    final category =
        session.repository!.snapshot.categories.first;
    await tester.tap(find.text(category.name));
    await tester.pumpAndSettle();
    expect(find.text('GitHub'), findsOneWidget);
    expect(find.text('WeChat'), findsNothing);

    // 标签过滤：e1 挂「工作」（标签区在分类区下方，先滚入视口）。
    await tester.tap(find.text('全部账号'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('工作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('工作'));
    await tester.pumpAndSettle();
    expect(find.text('GitHub'), findsOneWidget);
    expect(find.text('WeChat'), findsNothing);

    // 激活态高亮：标签项选中。
    final activeTile = tester.widget<DesktopNavItem>(
      find.ancestor(of: find.text('工作'), matching: find.byType(DesktopNavItem)),
    );
    expect(activeTile.selected, isTrue);
  });

  testWidgets('列表选中与详情联动；删除后详情回落空态', (tester) async {
    await pumpShell(tester);
    await tester.tap(find.text('GitHub'));
    await tester.pumpAndSettle();
    // 详情面板加载（分类行 + 复制按钮外显；侧栏也有「分类」分区标题）。
    expect(find.text('分类'), findsWidgets);
    expect(find.byTooltip('复制分类'), findsOneWidget);
    expect(find.byTooltip('复制账号'), findsOneWidget);
    expect(container.read(selectedEntryIdProvider), 'e1');

    // 删除 → 确认 → 详情回落空态。整条交互链（含首次点击）须在
    // runAsync 内发起：FakeAsync 区内启动的 async 链永不接收真实
    // 写盘完成事件。
    await tester.runAsync(() async {
      await tester.tap(find.byTooltip('删除（进回收站）'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('移入回收站'));
      final deadline = DateTime.now().add(const Duration(seconds: 10));
      while (container.read(selectedEntryIdProvider) != null &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    });
    await tester.pumpAndSettle();
    expect(container.read(selectedEntryIdProvider), isNull);
    expect(find.text('在左侧选择一个账号查看详情'), findsOneWidget);
  });

  testWidgets('搜索即时过滤（Ctrl+F 聚焦后输入）', (tester) async {
    await pumpShell(tester);
    await sendChord(tester, LogicalKeyboardKey.keyF);
    await tester.pumpAndSettle();
    // Ctrl+F 已聚焦全局搜索框（主焦点位于搜索框子树内）。
    final focusContext = FocusManager.instance.primaryFocus?.context;
    expect(focusContext, isNotNull);
    final searchContext = tester.element(find.byType(TextField).first);
    var focusInSearch = focusContext == searchContext;
    focusContext!.visitAncestorElements((element) {
      if (element == searchContext) {
        focusInSearch = true;
        return false;
      }
      return true;
    });
    expect(focusInSearch, isTrue);
    await tester.enterText(find.byType(TextField).first, 'git');
    await tester.pumpAndSettle();
    expect(find.text('GitHub'), findsOneWidget);
    expect(find.text('WeChat'), findsNothing);
  });

  testWidgets('快捷键：↑↓ 移动选中、Enter 选中首条、Esc 清除、Ctrl+N 开对话框、Ctrl+L 锁定',
      (tester) async {
    await pumpShell(tester);
    expect(container.read(selectedEntryIdProvider), isNull);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(container.read(selectedEntryIdProvider), 'e1');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(container.read(selectedEntryIdProvider), 'e2');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    expect(container.read(selectedEntryIdProvider), 'e1');

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(container.read(selectedEntryIdProvider), isNull);

    // Enter：无选中时选中第一条并打开详情。
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(container.read(selectedEntryIdProvider), 'e1');

    // Esc 后 Ctrl+N 打开新增对话框。
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    await sendChord(tester, LogicalKeyboardKey.keyN);
    await tester.pumpAndSettle();
    // 对话框标题 + 列表底部主按钮各一处。
    expect(find.text('新增账号'), findsNWidgets(2));
    // Esc 关闭（未修改无二次确认），列表底部主按钮仍在。
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('新增账号'), findsOneWidget);

    // Ctrl+L 立即锁定（锁定即回到解锁页语义，由会话阶段承载）。
    await sendChord(tester, LogicalKeyboardKey.keyL);
    await tester.pump();
    expect(container.read(sessionProvider).phase, AppPhase.locked);
  });

  testWidgets('侧栏折叠 / 展开：64px 图标条，悬浮 tooltip 显示名称', (tester) async {
    await pumpShell(tester);
    await tester.tap(find.byTooltip('折叠侧栏'));
    await tester.pumpAndSettle();
    // 折叠态：导航名称不再渲染，图标带 tooltip。
    expect(find.text('全部账号'), findsNothing);
    expect(find.byTooltip('全部账号'), findsWidgets);
    expect(find.byTooltip('折叠侧栏'), findsNothing);

    await tester.tap(find.byTooltip('展开侧栏'));
    await tester.pumpAndSettle();
    expect(find.text('全部账号'), findsOneWidget);
    expect(find.byTooltip('折叠侧栏'), findsOneWidget);
  });

  testWidgets('900×600 最小窗口：展开 / 折叠两态均无布局异常', (tester) async {
    await pumpShell(tester, size: const Size(900, 600));
    expect(tester.takeException(), isNull);
    expect(find.text('GitHub'), findsOneWidget);

    await tester.tap(find.byTooltip('折叠侧栏'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('GitHub'), findsOneWidget);
  });

  testWidgets('暗色主题下桌面壳可用', (tester) async {
    await pumpShell(tester, dark: true);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('GitHub'));
    await tester.pumpAndSettle();
    expect(find.text('分类'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('设置双栏：目录切换内容面板；局域网同步整页视图', (tester) async {
    await pumpShell(tester);
    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();
    // 左目录常驻 + 右内容面板（外观默认展示主题模式分段）。
    expect(find.text('主题模式'), findsOneWidget);
    expect(find.text('登录安全'), findsOneWidget);

    await tester.tap(find.text('登录安全'));
    await tester.pumpAndSettle();
    expect(find.text('登录二次验证（TOTP）'), findsNothing); // wide 布局无分区标题
    expect(find.textContaining('验证器丢失则主密码通道不可用'), findsOneWidget);

    // 局域网同步视图。
    await tester.tap(find.text('局域网同步'));
    await tester.pumpAndSettle();
    expect(find.text('开启局域网同步'), findsOneWidget);

    // 回到条目视图。
    await tester.tap(find.text('全部账号'));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);
  });

  testWidgets('桌面壳品牌常量随视图切换（lanSync 视图无手机 AppBar）', (tester) async {
    await pumpShell(tester);
    // 手机版 AppBar（Scaffold.appBar 的「Vaultly」标题页）不出现在桌面分支。
    await tester.tap(find.text('局域网同步'));
    await tester.pumpAndSettle();
    expect(find.byType(AppBar), findsNothing);
  });
}

/// 会话控制器桩：直接处于已解锁相位，lock 仅切换相位（测试环境无剪贴板 /
/// 解锁页门控副作用）。
class _StubSessionController extends SessionController {
  @override
  SessionState build() => const SessionState(phase: AppPhase.unlocked);

  @override
  void lock() {
    state = const SessionState(phase: AppPhase.locked);
  }
}

/// 平台通道假实现：仅会话编排所需的目录与安全存储桩（不依赖真实平台）。
class FakePlatformGateway extends PlatformGateway {
  FakePlatformGateway({required this.appDir});

  final String appDir;
  final Map<String, List<int>> secureStore = {};

  @override
  Future<String> getAppDataDir() async => appDir;

  @override
  Future<bool> isBiometricAvailable() async => false;

  @override
  Future<bool> authenticate({required String reason}) async => false;

  @override
  Future<void> secureWrite(String key, List<int> bytes) async {
    secureStore[key] = List<int>.of(bytes);
  }

  @override
  Future<Uint8List?> secureRead(String key) async {
    final value = secureStore[key];
    return value == null ? null : Uint8List.fromList(value);
  }

  @override
  Future<void> secureDelete(String key) async {
    secureStore.remove(key);
  }
}
