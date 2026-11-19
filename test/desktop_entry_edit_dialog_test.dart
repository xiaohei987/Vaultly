import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vaultly/models/vault_models.dart';
import 'package:vaultly/pages/desktop/entry_edit_dialog.dart';
import 'package:vaultly/services/crypto/kdf.dart';
import 'package:vaultly/services/crypto/key_wrapper.dart';
import 'package:vaultly/services/platform/platform_channels.dart';
import 'package:vaultly/services/settings_service.dart';
import 'package:vaultly/state/providers.dart';

/// 新增 / 编辑居中模态对话框验收（features/0009）：
/// - 保存走既有 repo.upsertEntry；新增成功后详情面板选中该条目；
/// - 编辑既有条目保存生效；
/// - Esc / 取消在有未保存修改时二次确认，无修改直接关闭；
/// - 桌面无扫码入口（TOTP 手动录入路径可用）。
void main() {
  late Directory tmp;
  late FakePlatformGateway platform;
  late SettingsService settings;
  late VaultSession session;
  late ProviderContainer container;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('vaultly_edit_dialog_test');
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
    // 预置分类为 UUID id，条目分类取首个内置分类。
    final categoryId = session.repository!.snapshot.categories.first.id;
    await session.repository!.addEntries([
      AccountEntry(
        id: 'e1',
        categoryId: categoryId,
        name: 'GitHub',
        account: 'user@example.com',
        password: 'Str0ng-Pass!',
        createdAt: 1000,
        updatedAt: 1000,
      ),
    ]);
    container = ProviderContainer(
      overrides: [
        platformGatewayProvider.overrideWithValue(platform),
        vaultSessionProvider.overrideWith((ref) async => session),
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


  /// 对话框表单为懒构建 ListView：目标控件可能已构建（缓存范围）但仍在
  /// 视口外，按可命中（hitTestable）判定并滚动到可见。
  Future<void> revealInDialog(WidgetTester tester, Finder finder) async {
    var tries = 0;
    while (finder.hitTestable().evaluate().isEmpty && tries < 12) {
      await tester.drag(find.byType(ListView).last, const Offset(0, -120));
      await tester.pumpAndSettle();
      tries++;
    }
    expect(finder.hitTestable().evaluate(), isNotEmpty,
        reason: '对话框中未找到可命中的目标控件');
  }


  /// 库文件落盘走 isolate 加密（cryptography 包）：在 FakeAsync 测试区内
  /// 以 runAsync 让真实异步完成，再回 pumpAndSettle。
  Future<void> tapSaveInRealAsync(WidgetTester tester) async {
    await tester.runAsync(() async {
      await tester.tap(find.widgetWithText(FilledButton, '保存'));
      await Future<void>.delayed(const Duration(milliseconds: 150));
    });
    await tester.pumpAndSettle();
  }

  Future<void> pumpHost(WidgetTester tester) async {
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: FilledButton(
                  onPressed: () => EntryEditDialog.show(context),
                  child: const Text('open-new'),
                ),
              ),
              floatingActionButton: Builder(
                builder: (context) => FloatingActionButton.extended(
                  onPressed: () =>
                      EntryEditDialog.show(context, entryId: 'e1'),
                  label: const Text('open-edit'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('新增：填写保存后条目入库且详情面板选中', (tester) async {
    await pumpHost(tester);
    await tester.tap(find.text('open-new'));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.widgetWithText(TextFormField, '名称 *').first,
      'NewSite',
    );
    await revealInDialog(
      tester,
      find.widgetWithText(TextFormField, '密码 / 密钥'),
    );
    await tester.enterText(
      find.widgetWithText(TextFormField, '密码 / 密钥').first,
      'P@ss-New',
    );
    await tapSaveInRealAsync(tester);

    expect(find.text('新增账号'), findsNothing); // 对话框已关闭
    final repo = session.repository!;
    final created = repo.snapshot.entries.firstWhere(
      (e) => e.name == 'NewSite',
    );
    expect(created.password, 'P@ss-New');
    // 新增成功后详情面板选中该条目。
    expect(container.read(selectedEntryIdProvider), created.id);
  });

  testWidgets('编辑：修改名称保存生效', (tester) async {
    await pumpHost(tester);
    await tester.tap(find.text('open-edit'));
    await tester.pumpAndSettle();
    expect(find.text('编辑账号'), findsOneWidget);

    final nameField = find.widgetWithText(TextFormField, '名称 *').first;
    await tester.enterText(nameField, 'GitHub Renamed');
    await tapSaveInRealAsync(tester);

    final updated = session.repository!.entryById('e1')!;
    expect(updated.name, 'GitHub Renamed');
  });

  testWidgets('Esc：无修改直接关闭，有修改先二次确认', (tester) async {
    await pumpHost(tester);
    await tester.tap(find.text('open-edit'));
    await tester.pumpAndSettle();

    // 无修改：Esc 直接关闭。
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    debugPrint('cats after open1: ${session.repository!.snapshot.categories.map((c) => c.id).toList()}');
    expect(find.text('编辑账号'), findsNothing);

    // 有修改：Esc 触发未保存确认；继续编辑保持打开，放弃后关闭。
    await tester.tap(find.text('open-edit'));
    await tester.pumpAndSettle();
    debugPrint('cats after open2: ${session.repository!.snapshot.categories.map((c) => c.id).toList()}');
    await tester.enterText(
      find.widgetWithText(TextFormField, '名称 *').first,
      'Dirty Change',
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('放弃未保存的修改？'), findsOneWidget);

    await tester.tap(find.text('继续编辑'));
    await tester.pumpAndSettle();
    expect(find.text('编辑账号'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    await tester.tap(find.text('放弃修改'));
    await tester.pumpAndSettle();
    expect(find.text('编辑账号'), findsNothing);
    // 放弃修改：库内名称未变。
    expect(session.repository!.entryById('e1')!.name, 'GitHub');

    // 取消按钮同样有未保存确认。
    await tester.tap(find.text('open-edit'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextFormField, '名称 *').first,
      'Dirty Change',
    );
    await tester.tap(find.widgetWithText(OutlinedButton, '取消'));
    await tester.pumpAndSettle();
    expect(find.text('放弃未保存的修改？'), findsOneWidget);
    await tester.tap(find.text('放弃修改'));
    await tester.pumpAndSettle();
    expect(find.text('编辑账号'), findsNothing);
  });

  testWidgets('桌面无扫码入口；TOTP 手动录入校验可用', (tester) async {
    await pumpHost(tester);
    await tester.tap(find.text('open-new'));
    await tester.pumpAndSettle();
    // 桌面（DesktopEnv.isDesktop）无扫码按钮；校验按钮存在。
    expect(find.byTooltip('扫码导入'), findsNothing);
    await revealInDialog(tester, find.byTooltip('校验密钥'));
    expect(find.byTooltip('校验密钥'), findsOneWidget);

    // 手动粘贴 otpauth 链接 + 校验，解析出算法 / 位数 / 周期并提示。
    await tester.enterText(
      find.widgetWithText(TextFormField, 'TOTP 密钥（Base32 或 otpauth:// 链接）')
          .first,
      'otpauth://totp/Vaultly:demo?secret=JBSWY3DPEHPK3PXP'
      '&issuer=Demo&algorithm=SHA1&digits=6&period=30',
    );
    // 输入后表单出现算法 / 位数 / 周期行导致布局下移，重新滚到按钮再点。
    await revealInDialog(tester, find.byTooltip('校验密钥'));
    await tester.tap(find.byTooltip('校验密钥'));
    await tester.pumpAndSettle();
    expect(find.textContaining('TOTP 密钥有效（SHA1'), findsOneWidget);
  });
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
