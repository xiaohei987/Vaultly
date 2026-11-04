# 0020 - release 构建局域网同步端口绑定失败修复

- 状态：已完成
- 日期：2026-11-04
- 类型：缺陷修复
- 关联：`docs/spec/features/0007-KeePass互操作与局域网同步.md`、`docs/spec/changes/0019-局域网同步二维码扫码下载KDBX实现.md`

## 变更内容

- `android/app/src/main/AndroidManifest.xml` 补充 `<uses-permission android:name="android.permission.INTERNET"/>`（局域网同步 WebDAV 服务绑定端口必需）；
- `LanSyncController.start()` 的兜底 catch 增加仅含异常类型的诊断日志（不落异常消息，避免环境细节进日志），便于 release 包下定位根因。

## 变更原因

Flutter 的 Android 模板默认仅在 debug / profile 清单声明 `INTERNET` 权限，`main` 清单（release 包生效）缺失。Android 上无该权限时 `ServerSocket.bind()` 直接抛异常——表现为 debug（`flutter run`）一切正常、release APK 开启局域网同步必失败，被控制器的固定文案兜底为「服务端口不可用」，误导排查方向。

## 影响范围

- Android：`main` 清单新增权限（release / debug 统一生效）；不触碰平台通道与原生双端代码。
- 诊断：`lib/state/providers.dart` 一行日志，UI 文案与行为不变。

## 验证方式

真机 `adb install -r` 后 `dumpsys package com.vaultly.app` 显示 `INTERNET: granted=true`；`flutter analyze` 零告警、`flutter test` 全量通过（187 例）；真机开启局域网同步不再报错（回归 features/0007 既有 WebDAV 流程）。
