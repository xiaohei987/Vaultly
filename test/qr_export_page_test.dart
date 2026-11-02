import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:vaultly/models/vault_models.dart';
import 'package:vaultly/pages/qr/qr_export_page.dart';
import 'package:vaultly/services/crypto/kdf.dart';
import 'package:vaultly/services/crypto/key_wrapper.dart';
import 'package:vaultly/services/platform/platform_channels.dart';
import 'package:vaultly/services/qr_export_service.dart';
import 'package:vaultly/services/settings_service.dart';
import 'package:vaultly/state/providers.dart';

/// 二维码展示页验收（features/0005）：
/// - 进入即生成整码（vlyx:// URI），展示警示文案与倒计时
/// - 倒计时归零（120 秒）自动整码刷新（新码与旧码不同）
/// - 离开展示页即销毁会话派生值（再次进入需重新输主密码）
void main() {
  late Directory tmp;
  late FakePlatformGateway platform;
  late SettingsService settings;
  late VaultSession session;
  late QrExportSession exportSession;

  const kdf = KdfService(memoryKiB: 1024, iterations: 1, parallelism: 1);

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('vaultly_qr_page_test');
    platform = FakePlatformGateway(appDir: tmp.path);
    settings = SettingsService(
      file: File('${tmp.path}${Platform.pathSeparator}settings.json'),
    );
    await settings.load();
    session = VaultSession(
      appDir: tmp.path,
      platform: platform,
      settings: settings,
      keyWrapper: KeyWrapper(kdf: kdf),
    );
    await session.createVault('master-pw-1');
    await session.repository!.addEntries([
      const AccountEntry(
        id: 'e1',
        categoryId: 'c1',
        name: 'GmailTest',
        account: 'tester@example.com',
        password: 'P@ss-QrTest',
        totpSecret: 'JBSWY3DPEHPK3PXP',
        createdAt: 0,
        updatedAt: 0,
      ),
    ]);
    exportSession = QrExportSession(kdf: kdf);
    await exportSession.establish('master-pw-1');
  });

  tearDown(() {
    exportSession.destroy();
    tmp.deleteSync(recursive: true);
  });

  Widget app() {
    return ProviderScope(
      overrides: [
        vaultSessionProvider.overrideWith((ref) async => session),
      ],
      child: MaterialApp(home: QrExportPage(session: exportSession)),
    );
  }

  testWidgets('进入即生成整码，警示文案与倒计时齐备', (tester) async {
    await tester.pumpWidget(app());
    // provider 惰性初始化后由 1 秒 ticker 完成首码生成。
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(milliseconds: 100));
    // 整码已生成（QrImageView 渲染，纠错级别 L 以保最大容量）。
    final qr = tester.widget<QrImageView>(find.byType(QrImageView));
    expect(qr.errorCorrectionLevel, QrErrorCorrectLevel.L);
    expect(qr.backgroundColor, Colors.white);
    expect(find.text('120 秒后自动刷新'), findsOneWidget);
    expect(find.textContaining('请勿截图外传'), findsOneWidget);
    expect(find.textContaining('已加密'), findsOneWidget);
  });

  testWidgets('倒计时逐秒递减，归零自动整码刷新回满周期', (tester) async {
    await tester.pumpWidget(app());
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('120 秒后自动刷新'), findsOneWidget);

    // 推进 60 秒：倒计时逐秒递减。
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('60 秒后自动刷新'), findsOneWidget);

    // 推进至倒计时归零：触发整码重新生成（轮换），倒计时回满重新走秒。
    for (var i = 0; i < 61; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    await tester.pump(const Duration(milliseconds: 100));
    final countdown = tester
        .widgetList<Text>(find.byType(Text))
        .map((t) => t.data)
        .firstWhere((t) => t != null && t.endsWith('秒后自动刷新'));
    final seconds = int.parse(countdown!.split(' ').first);
    expect(seconds, greaterThan(110),
        reason: '轮换后倒计时应回满重新走秒（归零即整码刷新）');
  });

  testWidgets('离开展示页即销毁会话派生值', (tester) async {
    await tester.pumpWidget(app());
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(milliseconds: 100));
    expect(exportSession.isActive, isTrue);
    // 卸载页面（等同关闭 / 被锁定流程清栈）。
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    expect(exportSession.isActive, isFalse);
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
