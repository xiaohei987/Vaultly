# 0017 - KeePass 互操作立项（ADR + 规格）

- 状态：已完成（2026-11-04 实现落地；实机验收项见 features/0007 标注）
- 日期：2026-11-03
- 类型：功能
- 关联：`docs/spec/features/0007-KeePass互操作与局域网同步.md`、`docs/adr/0011-KeePass互操作方案.md`

## 变更内容

新增 ADR 0011 与功能规格 features/0007（草案），确立与 KeePass 生态的互操作方案：

- 互操作格式：KDBX 双向读写（导出 + 导入合并）；
- 库选型：`kpasslib`（MIT，纯 Dart，内置合并引擎；审计后接入）；
- 同步拓扑：局域网 WebDAV 文件通道 + Vaultly 中心副本合并（iOS 端仅打开 / 编辑 / 保存，不依赖 KeePassium Premium）；
- 附带对「无网络依赖」基线的边界修订：允许用户显式开启的局域网设备间文件传输，仍无云依赖、无后端。

同步更新 `docs/adr/README.md`、`docs/spec/features/README.md`、`docs/spec/changes/README.md` 三个索引。

## 变更原因

iOS 端日常查看改由 KeePass 生态应用承担，绕开 Codemagic 云端 iOS 构建链路的维护成本；需要 Vaultly 与 KeePass 生态的双向数据互通与同局域网设备同步能力。

## 影响范围

- 文档：`docs/adr/`（新增 0011）、`docs/spec/features/`（新增 0007）、三个目录 README 索引。
- 代码：暂无改动。后续实现预计新增 KDBX 导出 / 导入服务、局域网 WebDAV 服务模块与设置页「KeePass 互操作」入口（尚未开始）。
- 平台：Android 端为同步主控；iOS 端日常查看由第三方 KeePass 应用承担；不触碰平台通道与原生双端文件；既有 iOS 构建路径（Codemagic）不受影响。

## 实现落地（2026-11-04）

- 依赖：新增 `kpasslib` 1.1.2（MIT，直接 pub 依赖，源码审计通过）与 `shelf` 1.4.3（纯 Dart WebDAV）；均为纯 Dart 包，未触碰平台通道与原生双端文件。
- 代码：`lib/services/keepass/`（字段映射契约 / 品牌图标编解码 / KDBX 导出 / KDBX 导入合并 / 最小 WebDAV 服务器 / 局域网同步编排）、`lib/pages/keepass/`（导出 / 导入 / 局域网同步三页）、设置页「KeePass 互操作」分组、`VaultRepository.mutateState` / `allData` 扩展与锁库停服接线（`SessionController.lock()`）。
- 测试：新增 `kdbx_field_map_test` / `kdbx_roundtrip_test` / `brand_icon_codec_test` / `webdav_server_test` / `lan_sync_service_test`，覆盖验收标准中全部可单测条目（往返字段级等价、UUID 稳定映射、修改时间取新、品牌哈希反查、密码错误不触碰库、认证 401、ETag 412、停服端口不可达、日志红线）；`flutter analyze` 零告警、`flutter test` 全量通过。
- 待实机验收：KeePassXC 桌面 / KeePassium iOS 实机开箱与同网段 WebDAV 实测（features/0007 验收标准已标注）。

## 验证方式

文档层面：三个索引可达、新增文档互相引用一致、符合各目录模板与状态约定。实现落地后：按 features/0007 验收标准逐项勾选并回填，变更记录转「已完成」，同步更新根 `README.md`。
