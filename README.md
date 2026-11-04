# Vaultly

本地优先的加密账号管理应用（iOS / Android，Flutter）。

主密码保护全库加密的账号库，支持 TOTP 二次验证、生物识别解锁、加密备份导出/恢复、CSV 导入，以及与 KeePass 生态的双向互通和局域网设备同步。无后端、无云依赖，数据只存在本机。

## 核心特性

- **全库加密**：Argon2id 派生密钥 + AES-256-GCM 加密落盘，主密码不设找回
- **类型分类**：AI 助手 / 社交媒体 / 邮箱 / 购物 / 游戏等 13 类内置分类，支持自定义
- **品牌图标**：130+ 常见服务品牌 logo（国内外均衡，含 X/Grok、Google、Microsoft、Steam、Netflix 等海外主流服务），列表 / 详情页离线渲染，支持按名称自动识别
- **TOTP 二次验证**：自实现 HMAC + Base32 令牌生成，支持扫码录入
- **生物识别解锁**：通过自建平台通道调用系统 Keystore / Keychain，支持指纹与人脸；设备具备可用生物识别即默认开启，进入锁定页自动调起系统认证；每 72 小时需输入一次主密码，防止长期只用生物识别而遗忘主密码
- **加密备份**：导出/恢复加密备份文件
- **CSV 导入**：从常见密码管理器迁移数据
- **面对面转移**：主页一键展示全账号加密二维码（主密码派生 + 每 2 分钟自动轮换失效），另一台设备扫码输入主密码即可导入
- **KeePass 互操作**：全库导出为标准 `.kdbx` 文件（含品牌图标与 TOTP 配置），可被 KeePassXC / KeePassium / Strongbox 等打开；`.kdbx` 文件亦可合并导入回本应用（按条目修改时间取新，不产生重复条目）
- **局域网同步**：可选开启内置 WebDAV 服务，同一 Wi-Fi 内的 KeePass 应用可直接打开并编辑托管库文件，本应用自动感知变更并合并（合并只在本应用侧发生；令牌认证 + 过期写拒绝，开启后持续运行——锁库与重启应用后均自动恢复且连接配置不变，KeePass 侧配置一次终身有效，仅修改库密码才轮换凭据）；本应用内的改动也会自动更新托管库文件，KeePass 侧刷新即可取到最新；扫描页面二维码即可打开配置引导页——一键下载托管库文件零配置导入，或一键复制凭据照指引在 KeePass 应用添加 WebDAV 远程位置实现持续同步

## 技术栈

| 领域 | 选型 |
| --- | --- |
| 框架 | Flutter（Dart SDK ^3.13.7） |
| 状态管理 | flutter_riverpod 3.x，手写 Notifier |
| 加密 | `cryptography` 包（Argon2id + AES-256-GCM） |
| 品牌图标 | 内置离线资产 + `flutter_svg` 渲染 |
| 二维码 | `qr_flutter` 纯 Dart 渲染（扫码经自建平台通道） |
| KeePass 互操作 | `kpasslib`（MIT，KDBX 读写）+ `shelf`（局域网 WebDAV 服务） |
| 平台能力 | 自建 MethodChannel，不依赖第三方插件 |

## 快速开始

```bash
flutter pub get    # 安装依赖
flutter analyze    # 静态检查
flutter test       # 全量单测
flutter run        # 运行（Android minSdk 26）
```

## 项目结构

```
lib/
├── pages/            # 页面 Widget（含 keepass/：KDBX 导出导入与局域网同步）
├── widgets/          # 可复用 Widget
├── state/            # 全局 Riverpod Provider
├── models/           # 数据模型
├── services/         # 业务服务（会话、仓储、加密、备份、keepass/ 互操作等）
└── core/             # 无依赖纯工具
```

## 文档

设计与决策文档见 [docs/](docs/README.md)：

- `docs/spec/` — 功能规格与接口定义
- `docs/adr/` — 架构决策记录（ADR）

## 许可证

本项目暂未附带开源许可证。
