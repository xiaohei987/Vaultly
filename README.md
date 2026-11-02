# Vaultly

本地优先的加密账号管理应用（iOS / Android，Flutter）。

主密码保护全库加密的账号库，支持 TOTP 二次验证、生物识别解锁、加密备份导出/恢复与 CSV 导入。无后端、无网络依赖，数据只存在本机。

## 核心特性

- **全库加密**：Argon2id 派生密钥 + AES-256-GCM 加密落盘，主密码不设找回
- **类型分类**：AI 助手 / 社交媒体 / 邮箱 / 购物 / 游戏等 13 类内置分类，支持自定义
- **品牌图标**：130+ 常见服务品牌 logo（国内外均衡，含 X/Grok、Google、Microsoft、Steam、Netflix 等海外主流服务），列表 / 详情页离线渲染，支持按名称自动识别
- **TOTP 二次验证**：自实现 HMAC + Base32 令牌生成，支持扫码录入
- **生物识别解锁**：通过自建平台通道调用系统 Keystore / Keychain，支持指纹与人脸；设备具备可用生物识别即默认开启，进入锁定页自动调起系统认证；每 72 小时需输入一次主密码，防止长期只用生物识别而遗忘主密码
- **加密备份**：导出/恢复加密备份文件
- **CSV 导入**：从常见密码管理器迁移数据
- **面对面转移**：主页一键展示全账号加密二维码（主密码派生 + 每 2 分钟自动轮换失效），另一台设备扫码输入主密码即可导入

## 技术栈

| 领域 | 选型 |
| --- | --- |
| 框架 | Flutter（Dart SDK ^3.13.7） |
| 状态管理 | flutter_riverpod 3.x，手写 Notifier |
| 加密 | `cryptography` 包（Argon2id + AES-256-GCM） |
| 品牌图标 | 内置离线资产 + `flutter_svg` 渲染 |
| 二维码 | `qr_flutter` 纯 Dart 渲染（扫码经自建平台通道） |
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
├── pages/            # 页面 Widget
├── widgets/          # 可复用 Widget
├── state/            # 全局 Riverpod Provider
├── models/           # 数据模型
├── services/         # 业务服务（会话、仓储、加密、备份等）
└── core/             # 无依赖纯工具
```

## 文档

设计与决策文档见 [docs/](docs/README.md)：

- `docs/spec/` — 功能规格与接口定义
- `docs/adr/` — 架构决策记录（ADR）

## 许可证

本项目暂未附带开源许可证。
