import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:vaultly/services/platform/platform_channels.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('vaultly/platform');
  final gateway = PlatformGateway();

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  group('PlatformGateway.scanQrCode（features/0004）', () {
    test('识别文本原样返回', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'scanQrCode') {
          return 'otpauth://totp/GitHub:me?secret=JBSWY3DPEHPK3PXP';
        }
        return null;
      });
      final text = await gateway.scanQrCode();
      expect(
        text,
        'otpauth://totp/GitHub:me?secret=JBSWY3DPEHPK3PXP',
      );
    });

    test('用户取消返回 null（与 pickFile 语义对齐）', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'scanQrCode') {
          return null;
        }
        return null;
      });
      expect(await gateway.scanQrCode(), isNull);
    });

    test('相机权限被拒透传 camera_permission_denied 错误码', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'scanQrCode') {
          throw PlatformException(
            code: 'camera_permission_denied',
            message: '相机权限被拒绝',
          );
        }
        return null;
      });
      await expectLater(
        gateway.scanQrCode(),
        throwsA(
          isA<PlatformException>().having(
            (e) => e.code,
            'code',
            'camera_permission_denied',
          ),
        ),
      );
    });

    test('扫码失败透传 scan_failed 错误码', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'scanQrCode') {
          throw PlatformException(code: 'scan_failed', message: '相机初始化失败');
        }
        return null;
      });
      await expectLater(
        gateway.scanQrCode(),
        throwsA(
          isA<PlatformException>()
              .having((e) => e.code, 'code', 'scan_failed'),
        ),
      );
    });
  });

  group('PlatformGateway.openAppSettings（features/0004 权限引导）', () {
    test('成功打开返回 true', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'openAppSettings') {
          return true;
        }
        return null;
      });
      expect(await gateway.openAppSettings(), isTrue);
    });

    test('通道异常返回 false 不抛出', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'openAppSettings') {
          throw PlatformException(code: 'settings_failed');
        }
        return null;
      });
      expect(await gateway.openAppSettings(), isFalse);
    });
  });
}
