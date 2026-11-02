import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:vaultly/services/settings_service.dart';

/// 本地设置验收（features/0006）：新增字段持久化往返 + 主密码保活窗口边界。
void main() {
  late Directory tmp;
  late SettingsService settings;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('vaultly_settings_test');
    settings = SettingsService(
      file: File('${tmp.path}${Platform.pathSeparator}settings.json'),
    );
    await settings.load();
  });

  tearDown(() {
    tmp.deleteSync(recursive: true);
  });

  Future<SettingsService> reload() async {
    final service = SettingsService(
      file: File('${tmp.path}${Platform.pathSeparator}settings.json'),
    );
    await service.load();
    return service;
  }

  test('lastMasterPasswordAt / biometricOptOut 持久化往返（features/0006）', () async {
    expect(settings.lastMasterPasswordAt, isNull);
    expect(settings.biometricOptOut, isFalse);

    final timestamp = DateTime.now().millisecondsSinceEpoch;
    settings.lastMasterPasswordAt = timestamp;
    settings.biometricOptOut = true;
    await settings.save();

    final loaded = await reload();
    expect(loaded.lastMasterPasswordAt, timestamp);
    expect(loaded.biometricOptOut, isTrue);
    // 杀进程重启后保活状态保持正确：时间戳仍在，窗口判定不丢。
    expect(loaded.masterPasswordKeepAliveExpired, isFalse);
  });

  test('保活窗口边界：71 小时 59 分未超期，72 小时整超期（features/0006）', () {
    final now = DateTime.now().millisecondsSinceEpoch;
    final keepAliveMs = SettingsService.masterPasswordKeepAlive.inMilliseconds;

    settings.lastMasterPasswordAt =
        now - keepAliveMs + const Duration(minutes: 1).inMilliseconds;
    expect(settings.masterPasswordKeepAliveExpired, isFalse);

    settings.lastMasterPasswordAt = now - keepAliveMs;
    expect(settings.masterPasswordKeepAliveExpired, isTrue);
  });

  test('无保活时间戳记录视为超期（features/0006）', () {
    expect(settings.lastMasterPasswordAt, isNull);
    expect(settings.masterPasswordKeepAliveExpired, isTrue);
  });

  test('markMasterPasswordVerified 写入当前时间并持久化（features/0006）', () async {
    settings.lastMasterPasswordAt = 1;
    expect(settings.masterPasswordKeepAliveExpired, isTrue);

    final before = DateTime.now().millisecondsSinceEpoch;
    await settings.markMasterPasswordVerified();

    expect(settings.lastMasterPasswordAt, greaterThanOrEqualTo(before));
    expect(settings.masterPasswordKeepAliveExpired, isFalse);
    expect((await reload()).lastMasterPasswordAt, settings.lastMasterPasswordAt);
  });

  test('设置文件损坏时新增字段回到默认值', () async {
    await settings.file.writeAsString('not-json');
    final loaded = await reload();
    expect(loaded.lastMasterPasswordAt, isNull);
    expect(loaded.biometricOptOut, isFalse);
    expect(loaded.masterPasswordKeepAliveExpired, isTrue);
  });
}
